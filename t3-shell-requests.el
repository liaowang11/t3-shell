;;; t3-shell-requests.el --- T3 Shell: request cards beside approvals and questions -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; An agent can ask the user for a secret (`request_secret'), to link another machine
;; (`t3_environment_link'), to move the thread to one (`t3_thread_handoff') or to send a
;; report to the T3 team (`t3_feedback').  Stock shows each as a card in the timeline
;; (SecretRequestCard, LinkRequestCard, HandoffRequestCard, FeedbackRequestCard); once
;; answered, the card becomes a one-line outcome.  This file renders the cards and answers
;; them through the helper.  A secret is read with `read-passwd', sent once and cleared; a
;; pairing code is read the same way.  Neither is logged.  It also signs in to MCP servers.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'url-parse)
(require 't3-shell-client)
(require 't3-shell-session)
(require 't3-shell-ui)
(require 't3-shell-util)

(defvar t3-shell--session)
(declare-function t3-shell-open-thread "t3-shell")

(defconst t3-shell-requests-access-levels
  '(("read-only" . "Read only") ("approval-required" . "Supervised") ("auto-accept-edits" . "Auto-accept edits")
    ("auto" . "Auto") ("full-access" . "Full access"))
  "Stock's peer access levels and their names (ConnectAgentSurface accessConfig).")

;;;; Shared

(defun t3-shell-requests--origin (address)
  "Where ADDRESS leads: its scheme, host and port, or ADDRESS itself.
This is stock's linkDestination."
  (let* ((address (string-trim address))
         (url (url-generic-parse-url address)))
    (if (and (member (url-type url) '("http" "https")) (url-host url))
        (concat (url-type url) "://" (url-host url)
                (if (and (url-portspec url) (not (eql (url-portspec url) (url-scheme-get-property (url-type url) 'default-port))))
                    (format ":%s" (url-portspec url)) ""))
      address)))

(defun t3-shell-requests-check-key ()
  "Refuse an n that was meant to move on but has just reached a request.
The key moves between items above the prompt, and rejects on a request."
  (when (and (eq last-command 't3-shell-ui-next-item) (equal (this-command-keys) "n"))
    (user-error "This request needs your answer; press n again to reject it")))

(defun t3-shell-requests--card (title lines buttons note &optional request-id kind actions)
  "A pending request card: bold TITLE, dim LINES, BUTTONS and a dim NOTE.
When REQUEST-ID is non-nil, tag the card as a navigable pending request of KIND
with optional ACTIONS alist."
  (let ((card (concat (propertize (concat "  " title) 'face 'bold) "\n"
                      (mapconcat (lambda (line) (concat "  " (propertize line 'face 't3-shell-dim) "\n")) (delq nil lines) "")
                      "  " (string-join buttons "  ") "\n"
                      (if note (concat "  " (propertize note 'face 't3-shell-dim) "\n") "")
                      "\n"))
        (map (make-sparse-keymap)))
    (when request-id
      (set-keymap-parent map t3-shell-ui-button-map)
      (pcase-dolist (`(,key . ,action) '(("y" . accept) ("n" . decline) ("v" . view)))
        (when-let* ((run (alist-get action actions)))
          (define-key map key (lambda () (interactive) (t3-shell-requests-check-key) (funcall run)))))
      (add-text-properties 0 (length card)
                           `(t3-shell-request ,request-id t3-shell-request-kind ,kind keymap ,map
                             ,@(and actions `(t3-shell-request-actions ,actions)))
                           card))
    card))

(defun t3-shell-requests--outcome (glyph text)
  (propertize (concat (propertize (concat "  " glyph " " text) 'face 't3-shell-dim) "\n") 't3-shell-notice t))

(defun t3-shell-requests--session ()
  (or t3-shell--session (user-error "Not in a T3 Shell buffer")))

(defun t3-shell-requests--answer (session method params done)
  "Send METHOD with PARAMS for SESSION's thread.
Report the outcome with DONE's text."
  (t3-shell-session-call session method params
                         (lambda (_result failure)
                           (message "T3: %s" (or failure done)))))

;;;; An approval in full

(declare-function t3-shell-respond "t3-shell")

(defvar-local t3-shell-requests--view nil
  "What this buffer shows: (SESSION . KEY).
KEY is the exact (ORIGIN ENVIRONMENT-ID THREAD-ID REQUEST-ID), since labels
and readable buffer names need not be unique.")

(defvar-local t3-shell-requests--shown nil "The `t3-shell-requests--change-state' this buffer shows.")

(defvar-keymap t3-shell-request-view-mode-map
  :doc "Keymap for `t3-shell-request-view-mode'."
  "y" #'t3-shell-request-view-allow
  "!" #'t3-shell-request-view-always-allow
  "+" #'t3-shell-request-view-allow-for-good
  "n" #'t3-shell-request-view-reject)
(t3-shell--evil-panel-keys t3-shell-request-view-mode-map "y" "!" "+" "n")

(define-derived-mode t3-shell-request-view-mode special-mode "T3 Request"
  "Read one T3 approval request in full and answer it.

\\{t3-shell-request-view-mode-map}"
  (t3-shell-wrap-lines)
  (setq-local header-line-format '((:eval (t3-shell-requests--view-header))))
  (setq-local revert-buffer-function (lambda (&rest _) (t3-shell-requests--draw-view))))

(defun t3-shell-requests--item (session request-id)
  "The approval item of REQUEST-ID in SESSION's transcript, or nil."
  (seq-some (lambda (row)
              (let ((item (alist-get 'item row)))
                (and (equal (alist-get 'type item) "approval_request")
                     (equal (alist-get 'requestId item) request-id)
                     item)))
            (alist-get 'visibleTurnItems (t3-shell-session-projection session))))

(defun t3-shell-requests--view-pending ()
  "This buffer's request while it waits, or nil."
  (pcase-let ((`(,session ,_ ,_ ,_ ,request-id) t3-shell-requests--view))
    (and (t3-shell-session-live-p session)
         (t3-shell-ui--pending-request (t3-shell-session-projection session) request-id))))

(defun t3-shell-requests--view-options ()
  "The decisions this buffer's request still takes, as (DECISION . LABEL)."
  (when-let* ((pending (t3-shell-requests--view-pending))
              ((not (t3-shell-ui-request-gone-p pending))))
    (t3-shell-ui--approval-options (t3-shell-requests--item (car t3-shell-requests--view) (alist-get 'id pending)))))

(defun t3-shell-requests--view-closed-reason ()
  "Why this buffer's request takes no answer."
  (if (t3-shell-requests--view-pending)
      "Provider process is gone.  Interrupt or restart the run to respond"
    "This request was already answered"))

(defconst t3-shell-requests--view-decisions
  '((t3-shell-request-view-allow "accept")
    (t3-shell-request-view-always-allow "acceptForSession" "acceptAlways")
    (t3-shell-request-view-allow-for-good "acceptAlways")
    (t3-shell-request-view-reject "decline" "cancel"))
  "The decisions each command of the request view stands for, best first.")

(defun t3-shell-requests--view-decision (command options)
  "The entry of OPTIONS that COMMAND answers with, or nil."
  (if (eq command 't3-shell-request-view-allow-for-good)
      ;; Without a choice for the session, that is what always allow means.
      (and (assoc "acceptForSession" options) (assoc "acceptAlways" options))
    (seq-some (lambda (decision) (assoc decision options)) (alist-get command t3-shell-requests--view-decisions))))

(defun t3-shell-requests--view-header ()
  (let ((options (t3-shell-requests--view-options)))
    (concat " "
            (if (null options) (propertize (if (t3-shell-requests--view-pending) "Provider process is gone" "Already answered")
                                             'face 'warning)
              (mapconcat (pcase-lambda (`(,command . ,_))
                           (when-let* ((option (t3-shell-requests--view-decision command options)))
                             (substitute-command-keys (format "\\[%s] %s   " command (cdr option)))))
                         t3-shell-requests--view-decisions))
            (if options "" "   ")
            (substitute-command-keys "\\[quit-window] Close"))))

(defun t3-shell-requests--view-answer (command)
  "Answer this buffer's request as COMMAND does, and close the buffer."
  (let* ((options (or (t3-shell-requests--view-options) (user-error "%s" (t3-shell-requests--view-closed-reason))))
         (decision (or (car (t3-shell-requests--view-decision command options))
                       (user-error "This request does not offer that")))
         (request-id (car (last t3-shell-requests--view)))
         (shell (t3-shell-session-buffer (car t3-shell-requests--view))))
    (with-current-buffer shell
      ;; As after an answer on the card, go on at the prompt.
      (dolist (window (get-buffer-window-list shell nil t))
        (when (equal request-id (get-text-property (window-point window) 't3-shell-request))
          (set-window-point window (point-max))))
      (t3-shell-respond request-id decision))
    (quit-window t)))

(defun t3-shell-request-view-allow ()
  "Allow the request shown here."
  (interactive nil t3-shell-request-view-mode)
  (t3-shell-requests--view-answer 't3-shell-request-view-allow))

(defun t3-shell-request-view-always-allow ()
  "Allow the request shown here, and others like it."
  (interactive nil t3-shell-request-view-mode)
  (t3-shell-requests--view-answer 't3-shell-request-view-always-allow))

(defun t3-shell-request-view-allow-for-good ()
  "Allow the request shown here and others like it, also after this session.
This is for a request that offers both; else use
`t3-shell-request-view-always-allow'."
  (interactive nil t3-shell-request-view-mode)
  (t3-shell-requests--view-answer 't3-shell-request-view-allow-for-good))

(defun t3-shell-request-view-reject ()
  "Reject the request shown here."
  (interactive nil t3-shell-request-view-mode)
  (t3-shell-requests--view-answer 't3-shell-request-view-reject))

(defun t3-shell-requests--change (session item)
  "The row of the change that approval ITEM of SESSION asks about, or nil.
The provider names both by the same id.  ACP agents send the change first,
and so does Codex since T3 0.1.18; before, it came only after the answer."
  (when-let* ((id (t3-shell-get item 'nativeItemRef 'nativeId)))
    (seq-find (lambda (row)
                (let ((other (alist-get 'item row)))
                  (and (equal (alist-get 'type other) "file_change")
                       (equal (t3-shell-get other 'nativeItemRef 'nativeId) id))))
              (alist-get 'visibleTurnItems (t3-shell-session-projection session)))))

(defun t3-shell-requests--change-state (session item)
  "What the view of approval ITEM of SESSION shows of the change.
It tells when the view is out of date."
  (when-let* ((change (alist-get 'item (t3-shell-requests--change session item))))
    (list (alist-get 'id change) (t3-shell-env-ready-p (t3-shell-session-env session))
          (t3-shell-ui--detail session change))))

(defun t3-shell-requests--insert-change (session item)
  "Insert the change that ITEM of SESSION asks about, or why there is none."
  (let ((row (t3-shell-requests--change session item)))
    (if (null row)
        (when (equal "file-change" (alist-get 'requestKind item))
          (insert "\n" (propertize "The agent sent no diff with this request.\n" 'face 'warning)))
      (pcase-let ((`(,change ,note) (t3-shell-ui--with-detail session (alist-get 'item row)))
                  (t3-shell-ui--checkout (t3-shell-ui--session-checkout session))
                  (t3-shell-tool-output-limit most-positive-fixnum))
        (insert "\n" (or (t3-shell-ui--diff change) "") (or note ""))
        (unless (bolp) (insert "\n"))
        (t3-shell-ui-load-detail session row)))
    (setq t3-shell-requests--shown (t3-shell-requests--change-state session item))))

(defun t3-shell-requests--draw-view ()
  (pcase-let* ((`(,session ,origin ,env-id ,thread-id ,request-id) t3-shell-requests--view)
               (item (or (t3-shell-requests--item session request-id)
                         (user-error "Approval %s is no longer in this transcript" request-id)))
               (inhibit-read-only t)
               (start nil))
    (erase-buffer)
    (let ((text (t3-shell-ui-request-text item)) (sent (t3-shell-string (alist-get 'prompt item))))
      (insert (propertize (t3-shell-ui-request-what item) 'face 'bold) "\n")
      (setq start (point))
      (insert text "\n")
      (when-let* ((notes (t3-shell-ui-request-notes item))) (insert "\n" (string-join notes "\n") "\n"))
      (when (and sent (not (equal sent (substring-no-properties text))))
        (insert "\n" (propertize "As the agent sent it:" 'face 'bold) "\n" sent "\n")))
    (t3-shell-requests--insert-change session item)
    (insert "\n" (propertize (concat (format "Server: %s\nOrigin: %s\n" (t3-shell-env-label (t3-shell-session-env session)) origin)
                                     (if env-id (format "Server ID: %s\n" env-id) "")
                                     (format "Thread: %s\nRequest: %s\n" thread-id request-id))
                             'face 't3-shell-dim))
    (goto-char start)
    (set-buffer-modified-p nil)))

(defun t3-shell-requests--update-view ()
  "Redraw this buffer if the change it asks about, or its diff, just arrived."
  (pcase-let ((`(,session ,_ ,_ ,_ ,request-id) t3-shell-requests--view))
    (when-let* ((item (t3-shell-requests--item session request-id))
                ((not (equal t3-shell-requests--shown (t3-shell-requests--change-state session item))))
                (places (mapcar (lambda (window) (cons window (window-point window)))
                                (get-buffer-window-list nil nil t)))
                (point (point)))
      (t3-shell-requests--draw-view)
      (goto-char (min point (point-max)))
      (pcase-dolist (`(,window . ,pos) places) (set-window-point window (min pos (point-max)))))))

(defun t3-shell-requests-view (session request-id)
  "Show SESSION's approval REQUEST-ID in a buffer of its own; return the window."
  (let* ((env (t3-shell-session-env session))
         (view (list session (t3-shell-env-url env) (or (t3-shell-session-env-id session) (t3-shell-env-id env))
                     (t3-shell-session-thread-id session) request-id))
         (known (seq-find (lambda (buffer) (equal (cdr view) (cdr (buffer-local-value 't3-shell-requests--view buffer))))
                          (buffer-list))))
    (unless (t3-shell-requests--item session request-id)
      (user-error "Approval %s is no longer in this transcript" request-id))
    (pop-to-buffer (or known (generate-new-buffer (format "*T3 Request: %s*"
                                                          (t3-shell--one-line (t3-shell-session-title session))))))
    (unless known (t3-shell-request-view-mode))
    ;; A reopened thread is another session.
    (unless (eq session (car t3-shell-requests--view))
      ;; Answered elsewhere: the header says so.
      (let ((token (let ((buffer (current-buffer)))
                     (t3-shell-subscribe-to :session session
                                            :on-event (lambda (_)
                                                        (when (buffer-live-p buffer)
                                                          (with-current-buffer buffer
                                                            (t3-shell-requests--update-view)
                                                            (force-mode-line-update))))))))
        (add-hook 'kill-buffer-hook (lambda () (t3-shell-unsubscribe token)) nil t)))
    (setq t3-shell-requests--view view)
    (t3-shell-requests--draw-view)
    (selected-window)))

;;;; Secret requests

(defun t3-shell-requests--secret-link (item)
  "The sign-in page for secret request ITEM.
That is its `url', else the first link in its reason."
  (let ((raw (or (t3-shell-string (alist-get 'url item))
                 (let ((reason (or (alist-get 'reason item) "")))
                   (and (string-match "https?://[^] \t\n<>\"'`[]+" reason)
                        (replace-regexp-in-string "[.,;:!?)]+\\'" "" (match-string 0 reason)))))))
    (when raw
      (let ((url (url-generic-parse-url raw)))
        (when (and (member (url-type url) '("http" "https")) (url-host url))
          (cons raw (url-host url)))))))

(defun t3-shell-requests-secret-card (item visibility)
  "Stock's SecretRequestCard for ITEM; VISIBILITY is the projected row's."
  (let ((label (or (t3-shell-string (alist-get 'label item)) "Secret"))
        (id (alist-get 'id item)))
    (pcase (alist-get 'secretStatus item)
      ("pending"
       (if (not (member visibility '(nil "local")))
           (t3-shell-requests--outcome "⋯" (concat label " · Waiting for an answer in the original thread"))
           (let ((link (t3-shell-requests--secret-link item)))
             (t3-shell-requests--card
              label
              (list (t3-shell-string (alist-get 'reason item))
                    (and link (t3-shell-string (alist-get 'url item)) (car link)))
              (delq nil (list (t3-shell-ui-button "Save securely (y)" (lambda () (t3-shell-answer-secret-request id))
                                                  "Type the secret; it is stored by T3 and never shown to the agent")
                              (and link (t3-shell-ui-button (concat "Open " (cdr link)) (lambda () (browse-url (car link)))))
                              (t3-shell-ui-button "Decline (n)" (lambda () (t3-shell-decline-secret-request id)))))
              (if (equal (alist-get 'delivery item) "file")
                  "Kept out of chat, in a private file this agent's commands can read for 24 hours"
                "Stored securely, never shown to the agent")
              id 'secret
              `((accept . ,(lambda () (t3-shell-answer-secret-request id)))
                (decline . ,(lambda () (t3-shell-decline-secret-request id))))))))
      ("saved" (t3-shell-requests--outcome "✓" (concat label " · Saved securely and kept private")))
      ("declined" (t3-shell-requests--outcome "–" (concat label " · Declined")))
      (_ (t3-shell-requests--outcome "–" (concat label " · Request ended"))))))

(defun t3-shell-answer-secret-request (item-id)
  "Answer the pending secret request ITEM-ID.
Paste the secret, or a provider reference."
  (let ((session (t3-shell-requests--session)))
    (t3-shell-session-call
     session "secret-request-options" `((itemId . ,item-id))
     (lambda (options failure)
       (if failure (message "T3: %s" failure)
         (t3-shell--continue-later #'t3-shell-requests--read-secret session item-id
                                   (append (alist-get 'sources options) nil)))))))

(defun t3-shell-requests--read-secret (session item-id sources)
  (let* ((item (alist-get 'item (seq-find (lambda (row) (equal (alist-get 'id (alist-get 'item row)) item-id))
                                          (alist-get 'visibleTurnItems (t3-shell-session-projection session)))))
         (label (or (t3-shell-string (alist-get 'label item)) "Secret"))
         (paste (or (t3-shell-string (alist-get 'placeholder item)) "Paste the secret"))
         (choices (cons (cons paste nil)
                        (mapcar (lambda (source) (cons (alist-get 'label source) source)) sources)))
         (source (and sources (cdr (assoc (completing-read (format "%s from: " label) choices nil t nil nil paste)
                                          choices)))))
    (if source
        (let ((reference (string-trim (read-string (format "%s reference (%s): " label
                                                           (alist-get 'referencePlaceholder source))))))
          (unless (string-empty-p reference)
            (t3-shell-requests--answer session "answer-secret-request"
                                       `((itemId . ,item-id) (action . "reference")
                                         (source . ,(alist-get 'id source)) (reference . ,reference))
                                       "Saved the reference securely")))
      (let ((secret (read-passwd (format "%s (%s): " label paste))))
        (unwind-protect
            (unless (string-empty-p (string-trim secret))
              (t3-shell-requests--answer session "answer-secret-request"
                                         `((itemId . ,item-id) (action . "save") (secret . ,secret))
                                         "Saved the secret securely"))
          (clear-string secret))))))

(defun t3-shell-decline-secret-request (item-id)
  "Decline the pending secret request ITEM-ID."
  (t3-shell-requests--answer (t3-shell-requests--session) "answer-secret-request"
                             `((itemId . ,item-id) (action . "decline")) "Declined the secret request"))

;;;; Link requests

(defun t3-shell-requests-link-card (item visibility)
  "Stock's LinkRequestCard for ITEM; VISIBILITY is the projected row's."
  (let* ((url (t3-shell-string (alist-get 'url item)))
         (target (and url (t3-shell-requests--origin url)))
         (id (alist-get 'id item)))
    (pcase (alist-get 'linkStatus item)
      ("pending"
       (if (not (member visibility '(nil "local")))
           (t3-shell-requests--outcome "⋯" "Waiting for an answer in the original thread")
         (t3-shell-requests--card
          (if target (format "Link %s to this server" target) "Link a machine to this server")
          (list (t3-shell-string (alist-get 'reason item)))
          (list (t3-shell-ui-button (if (or url (alist-get 'environmentId item)) "Review link… (y)" "Choose machine… (y)")
                                    (lambda () (t3-shell-answer-link-request id)))
                (t3-shell-ui-button "Decline (n)" (lambda () (t3-shell-decline-link-request id))))
          nil
          id 'link
          `((accept . ,(lambda () (t3-shell-answer-link-request id)))
            (decline . ,(lambda () (t3-shell-decline-link-request id)))))))
      ("linked"
       (let ((target (or (t3-shell-string (alist-get 'linkedLabel item)) target))
             (access (cdr (assoc (alist-get 'linkedAccess item) t3-shell-requests-access-levels))))
         (t3-shell-requests--outcome "✓" (concat (if target (concat "Linked " target) "Linked a machine")
                                                 (if access (concat " · " access) "")))))
      ("declined" (t3-shell-requests--outcome "–" (format "Link %s · Declined" (or target "a machine"))))
      ("failed" (t3-shell-requests--outcome "✗" (format "Could not link: %s" (or (t3-shell-string (alist-get 'failure item))
                                                                                  "the other server refused"))))
      (_ (t3-shell-requests--outcome "–" (format "Link %s · Request ended" (or target "a machine")))))))

(defun t3-shell-decline-link-request (item-id)
  "Decline the pending link request ITEM-ID."
  (t3-shell-requests--answer (t3-shell-requests--session) "answer-link-request"
                             `((itemId . ,item-id) (action . "decline")) "Declined the link request"))

(defun t3-shell-requests--read-access (default)
  (let ((choice (completing-read "Access for this link: " (mapcar #'cdr t3-shell-requests-access-levels) nil t nil nil
                                 (cdr (assoc (or default "approval-required") t3-shell-requests-access-levels)))))
    (car (rassoc choice t3-shell-requests-access-levels))))

(defun t3-shell-requests--link (session item-id url access code &optional environment-id)
  (unwind-protect
      (progn
        (when (string-blank-p (or code ""))
          (user-error "Pairing code cannot be empty"))
        (t3-shell-requests--answer session "answer-link-request"
                                   `((itemId . ,item-id) (action . "link") (url . ,url) (access . ,access) (pairingCode . ,code)
                                     ,@(and environment-id `((environmentId . ,environment-id))))
                                   (format "Linking %s" (t3-shell-requests--origin url))))
    (when (stringp code) (clear-string code))))

(defun t3-shell-answer-link-request (item-id)
  "Answer the pending link request ITEM-ID.
Choose a linked machine, a connected server, or an address."
  (let* ((session (t3-shell-requests--session))
         (item (alist-get 'item (seq-find (lambda (row) (equal (alist-get 'id (alist-get 'item row)) item-id))
                                          (alist-get 'visibleTurnItems (t3-shell-session-projection session))))))
    (if-let* ((url (t3-shell-string (alist-get 'url item))))
        ;; The agent named an address: review it, pick access, paste that machine's code.
        (let ((access (t3-shell-requests--read-access (alist-get 'requestedAccess item))))
          (when (yes-or-no-p (format "Link %s with %s access? " (t3-shell-requests--origin url)
                                     (cdr (assoc access t3-shell-requests-access-levels))))
            (t3-shell-requests--link session item-id url access
                                     (read-passwd (format "Pairing code from %s: " (t3-shell-requests--origin url)))
                                     (alist-get 'environmentId item))))
      (t3-shell-session-call
       session "link-request-peers" nil
       (lambda (links failure)
         (if failure (message "T3: %s" failure)
           (t3-shell--continue-later #'t3-shell-requests--choose-machine session item (append links nil))))))))

(defun t3-shell-requests--choose-machine (session item links)
  (let* ((item-id (alist-get 'id item))
         (wanted (alist-get 'environmentId item))
         (hint (t3-shell-string (alist-get 'hint item)))
         (here (t3-shell-env-id (t3-shell-session-env session)))
         (choices
          (append
           (mapcar (lambda (link)
                     (cons (format "%s · %s (linked)" (alist-get 'label link)
                                   (or (cdr (assoc (alist-get 'access link) t3-shell-requests-access-levels)) (alist-get 'access link)))
                           (list :existing (alist-get 'environmentId link))))
                   (seq-filter (lambda (link) (or (null wanted) (equal wanted (alist-get 'environmentId link)))) links))
           (mapcar (lambda (env) (cons (format "%s · %s (connected in Emacs)" (t3-shell-env-label env) (t3-shell-env-peer-address env))
                                       (list :connected env)))
                   (seq-filter (lambda (env) (and (t3-shell-env-peer-address env) (not (equal (t3-shell-env-id env) here))
                                                  (or (null wanted) (equal wanted (t3-shell-env-id env)))))
                               (t3-shell-connected-environments)))
           (list (cons "Another address…" (list :address)))))
         ;; Stock preselects the machine the agent's hint names.
         (default (or (and hint (seq-find (lambda (c) (string-match-p (regexp-quote hint) (car c))) choices))
                      (car choices)))
         (choice (cdr (assoc (completing-read "Link which machine: " (mapcar #'car choices) nil t nil nil (car default))
                             choices))))
    (pcase choice
      (`(:existing ,id)
       (t3-shell-requests--answer session "answer-link-request"
                                  `((itemId . ,item-id) (action . "use-existing") (environmentId . ,id))
                                  "Using the existing link"))
      (`(:connected ,env)
       (let ((access (t3-shell-requests--read-access (alist-get 'requestedAccess item))))
         (when (yes-or-no-p (format "Link %s with %s access? " (t3-shell-env-label env)
                                    (cdr (assoc access t3-shell-requests-access-levels))))
           ;; That server mints a one-time peer code; it never reaches the minibuffer.
           (t3-shell-request env "mint-link-request-code" `((environmentId . ,(t3-shell-env-id env)) (access . ,access))
                             (lambda (result failure)
                               (if failure (message "T3: %s" failure)
                                 (t3-shell-requests--link session item-id (alist-get 'url result) access
                                                          (alist-get 'code result) (t3-shell-env-id env))))))))
      (`(:address)
       (let* ((url (string-trim (read-string "Address of the other T3 server (verify it yourself): ")))
              (access (and (not (string-empty-p url)) (t3-shell-requests--read-access (alist-get 'requestedAccess item)))))
         (when (and access (yes-or-no-p (format "Link %s with %s access? " (t3-shell-requests--origin url)
                                                (cdr (assoc access t3-shell-requests-access-levels)))))
           (t3-shell-requests--link session item-id url access
                                    (read-passwd (format "Pairing code from %s: " (t3-shell-requests--origin url))))))))))

;;;; Reports to the T3 team

(defconst t3-shell-requests--feedback-kinds
  '(("bug" . "Bug") ("confusing" . "Confusing") ("missing_capability" . "Missing capability")
    ("wrong_docs" . "Wrong docs") ("other" . "Other"))
  "Stock's kinds of report and their names.")

(defun t3-shell-requests--feedback-fields (preview)
  "The filled fields of report PREVIEW, as (LABEL . TEXT)."
  (seq-filter #'cdr
              (mapcar (lambda (field) (cons (car field) (t3-shell-string (cdr field))))
                      `(("Kind" . ,(let ((kind (alist-get 'kind preview)))
                                     (or (cdr (assoc kind t3-shell-requests--feedback-kinds)) kind)))
                        ("About" . ,(alist-get 'subject preview))
                        ("Expected" . ,(alist-get 'expected preview))
                        ("Happened" . ,(alist-get 'actual preview))
                        ("Did instead" . ,(alist-get 'workaround preview))))))

(defun t3-shell-requests-feedback-card (item visibility)
  "Stock's FeedbackRequestCard for ITEM; VISIBILITY is the projected row's."
  (let* ((id (alist-get 'id item)) (title "Feedback for the T3 team")
         (view (lambda () (t3-shell-view-feedback-request id)))
         (send (lambda () (t3-shell-send-feedback-request id)))
         (decline (lambda () (t3-shell-decline-feedback-request id))))
    (pcase (alist-get 'feedbackStatus item)
      ((and "pending" (guard (member visibility '(nil "local"))))
       (t3-shell-requests--card
        "Send this report to the T3 team?"
        (append (mapcar (lambda (field) (concat (car field) ": " (t3-shell-ui--first-line (cdr field) 200)))
                        (t3-shell-requests--feedback-fields (alist-get 'preview item)))
                (list (and (t3-shell-get item 'preview 'trace) "Also an outline of the recent turns; View shows it.")))
        (list (t3-shell-ui-button "View (v)" view "Read everything the report holds")
              (t3-shell-ui-button "Send… (y)" send "Send it to the makers of T3 Code")
              (t3-shell-ui-button "Don't send (n)" decline))
        "Nothing leaves your machine unless you send it."
        id 'feedback `((accept . ,send) (decline . ,decline) (view . ,view))))
      ("pending" (t3-shell-requests--outcome "⋯" (concat title " · Waiting in the original thread")))
      ("sent" (t3-shell-requests--outcome "✓" (concat title " · Sent")))
      ("declined" (t3-shell-requests--outcome "–" (concat title " · Not sent")))
      (_ (t3-shell-requests--outcome "–" (concat title " · Closed without sending"))))))

(defun t3-shell-requests--turn-item (session item-id)
  "The item ITEM-ID of SESSION's transcript."
  (or (seq-some (lambda (row) (let ((item (alist-get 'item row))) (and (equal item-id (alist-get 'id item)) item)))
                (alist-get 'visibleTurnItems (t3-shell-session-projection session)))
      (user-error "This request is no longer in the transcript")))

(defun t3-shell-requests--insert-trace (trace)
  "Insert the outline TRACE of a report: a line per entry and the text it carries."
  (dolist (entry (alist-get 'entries trace))
    (let ((ms (alist-get 'durationMs entry)))
      (insert (propertize
               (format "Turn %s · %s\n" (alist-get 'turn entry)
                       (if (equal "tool" (alist-get 'type entry))
                           (string-join (delq nil (list (or (alist-get 'tool entry) "tool") (alist-get 'outcome entry)
                                                        (and ms (format (if (< ms 10000) "%.1f s" "%.0f s") (/ ms 1000.0)))))
                                        " · ")
                         (format "%s · %s characters" (if (equal "user" (alist-get 'type entry)) "You" "Agent")
                                 (or (alist-get 'length entry) 0))))
               'face 't3-shell-dim))
      (when-let* ((text (t3-shell-string (alist-get 'text entry)))) (insert text "\n"))))
  (when (t3-shell-truthy (alist-get 'truncated trace)) (insert (propertize "Shortened to fit.\n" 'face 't3-shell-dim))))

(defun t3-shell-view-feedback-request (item-id)
  "Show all that the pending report ITEM-ID would send."
  (let* ((session (t3-shell-requests--session))
         (item (t3-shell-requests--turn-item session item-id))
         (preview (alist-get 'preview item)))
    (with-current-buffer (get-buffer-create (format "*T3 Report: %s*" (t3-shell--one-line (t3-shell-session-title session))))
      (special-mode)
      (t3-shell-wrap-lines)
      (let ((inhibit-read-only t))
        (erase-buffer)
        (pcase-dolist (`(,label . ,text) (t3-shell-requests--feedback-fields preview))
          (insert (propertize label 'face 'bold) "\n" text "\n\n"))
        (when-let* ((trace (alist-get 'trace preview)))
          (insert (propertize "Outline of the recent turns" 'face 'bold) "\n")
          (t3-shell-requests--insert-trace trace))
        (when-let* ((trace (alist-get 'conversationTrace item)))
          (insert "\n" (propertize "Sent in its place only if you include the conversation" 'face 'bold) "\n")
          (t3-shell-requests--insert-trace trace))
        (goto-char (point-min)))
      (pop-to-buffer (current-buffer)))))

(defun t3-shell-requests--answer-feedback (item-id answer conversation done)
  (t3-shell-requests--answer (t3-shell-requests--session) "answer-feedback-request"
                             `((itemId . ,item-id) (answer . ,answer) (includeConversation . ,(if conversation t :false)))
                             done))

(defun t3-shell-send-feedback-request (item-id)
  "Send the pending report ITEM-ID to the T3 team.
Then ask whether the text of the conversation goes with it, when it may."
  (when (y-or-n-p "Send this report to the T3 team? ")
    (t3-shell-requests--answer-feedback
     item-id "send"
     (and (alist-get 'conversationTrace (t3-shell-requests--turn-item (t3-shell-requests--session) item-id))
          (y-or-n-p "Also send the text of the conversation? (C-g sends nothing) "))
     "Sent the report to the T3 team")))

(defun t3-shell-decline-feedback-request (item-id)
  "Do not send the pending report ITEM-ID."
  (t3-shell-requests--answer-feedback item-id "decline" nil "The report was not sent"))

;;;; Moving the thread to another machine

(defun t3-shell-requests-move-card (item visibility)
  "Stock's HandoffRequestCard for ITEM; VISIBILITY is the projected row's."
  (let* ((id (alist-get 'id item)) (title "Move this thread")
         (next (t3-shell-string (alist-get 'continuationPrompt item)))
         (move (lambda () (t3-shell-accept-move-request id)))
         (decline (lambda () (t3-shell-decline-move-request id))))
    (pcase (alist-get 'handoffStatus item)
      ((and "pending" (guard (member visibility '(nil "local"))))
       (t3-shell-requests--card
        "Move this thread to another machine?"
        (list (when-let* ((label (t3-shell-string (alist-get 'label item)))) (concat "The agent suggests " label "."))
              (and next (concat "It goes on there with: " (t3-shell-ui--first-line next 200))))
        (list (t3-shell-ui-button "Move… (y)" move "Choose the machine") (t3-shell-ui-button "Not now (n)" decline))
        "It moves with its conversation and its code, uncommitted changes included. This copy becomes read-only."
        id 'move `((accept . ,move) (decline . ,decline))))
      ("pending" (t3-shell-requests--outcome "⋯" (concat title " · Waiting for an answer in the original thread")))
      ("accepted"
       (let ((label (or (t3-shell-string (alist-get 'acceptedLabel item)) "another machine"))
             (failure (t3-shell-string (alist-get 'failure item))))
         (t3-shell-requests--outcome (if failure "✗" "✓")
                                     (concat title " · Accepted for " label (if failure (concat ", but it failed: " failure) "")))))
      ("declined" (t3-shell-requests--outcome "–" (concat title " · Declined")))
      (_ (t3-shell-requests--outcome "–" (concat title " · Closed"))))))

(defun t3-shell-decline-move-request (item-id)
  "Leave the thread here, as an answer to the pending request ITEM-ID."
  (t3-shell-requests--answer (t3-shell-requests--session) "cancel-handoff" `((itemId . ,item-id)) "The thread stays here"))

(defun t3-shell-accept-move-request (item-id)
  "Choose where the pending request ITEM-ID moves the thread, and move it."
  (let ((session (t3-shell-requests--session)))
    (t3-shell-requests--choose-move session (t3-shell-requests--turn-item session item-id))))

;;;###autoload
(defun t3-shell-move-thread ()
  "Move this thread, with its conversation and its code, to a linked machine.
This copy becomes read-only."
  (interactive nil t3-shell-mode)
  (t3-shell-requests--choose-move (t3-shell-requests--session) nil))

(defun t3-shell-requests--choose-move (session item)
  "Ask T3 where SESSION's thread can go, then move it there.
This answers the request ITEM when it is non-nil."
  (message "Asking the linked machines…")
  (t3-shell-session-call session "handoff-options" nil
                         (lambda (result failure)
                           (if failure (message "T3: %s" failure)
                             (t3-shell--continue-later #'t3-shell-requests--move session item
                                                       (append (alist-get 'options result) nil))))))

(defun t3-shell-requests--move-projects (target)
  "The projects on machine TARGET a thread can move into.
T3 names those with this repository; the others are known here when Emacs is
connected to that machine too."
  (let ((named (append (alist-get 'projectChoices target) nil))
        (env (seq-find (lambda (env) (equal (alist-get 'environmentId target) (t3-shell-env-id env))) (t3-shell-connected-environments))))
    (append named (seq-remove (lambda (project) (seq-some (lambda (other) (equal (alist-get 'id project) (alist-get 'id other))) named))
                              (and env (t3-shell-projects env))))))

(defun t3-shell-requests--machine-names (options)
  "An alist (NAME . OPTION) of OPTIONS, where machines of one name differ by id."
  (mapcar (lambda (option)
            (let ((label (alist-get 'label option)))
              (cons (if (cdr (seq-filter (lambda (other) (equal label (alist-get 'label other))) options))
                        (format "%s (%s)" label (alist-get 'environmentId option))
                      label)
                    option)))
          options))

(defun t3-shell-requests--move (session item options)
  "Move SESSION to one of the machines OPTIONS.
This answers the request ITEM when it is non-nil."
  (let* ((open (or (seq-filter (lambda (option) (or (null (alist-get 'reason option))
                                                    (t3-shell-truthy (alist-get 'projectSelectionRequired option))))
                               options)
                   (user-error "No linked machine can take this thread%s"
                               (if options
                                   (concat ": " (mapconcat (lambda (o) (format "%s: %s" (alist-get 'label o) (alist-get 'reason o)))
                                                           options "; "))
                                 ": link one in T3's settings first"))))
         (machines (t3-shell-requests--machine-names open))
         (wanted (seq-find (lambda (machine) (equal (alist-get 'environmentId item) (alist-get 'environmentId (cdr machine)))) machines))
         (name (t3-shell-read-choice "Move to machine: " (mapcar #'car machines) nil
                                     ;; Several and no suggestion: none is the obvious one.
                                     (car (or wanted (and (null (cdr machines)) (car machines))))))
         (target (cdr (assoc name machines)))
         (environment (alist-get 'environmentId target))
         ;; The project the agent named holds only for the machine it named.
         (project (or (and (equal environment (alist-get 'environmentId item)) (t3-shell-string (alist-get 'projectId item)))
                      (and (t3-shell-truthy (alist-get 'projectSelectionRequired target))
                           (let ((choices (mapcar (lambda (choice)
                                                    (cons (format "%s · %s" (alist-get 'title choice) (alist-get 'workspaceRoot choice))
                                                          (alist-get 'id choice)))
                                                  (t3-shell-requests--move-projects target))))
                             (unless choices
                               (user-error "%s" (or (alist-get 'reason target) "No project is available on that machine")))
                             (cdr (assoc (t3-shell-read-choice (format "Project on %s: " name) choices)
                                         choices)))))))
    (when (yes-or-no-p (format "Move this thread, with its uncommitted changes, to %s? " name))
      (t3-shell-requests--answer session "start-handoff"
                                 `(,@(and item `((itemId . ,(alist-get 'id item)))) (environmentId . ,environment)
                                   ,@(and project `((projectId . ,project))))
                                 (format "Moving the thread to %s" name)))))

(defun t3-shell-requests--handoff (session)
  "Where SESSION's thread is moving or has moved, or nil."
  (alist-get 'handoff (t3-shell-session-row session)))

(defun t3-shell-requests-check-moved (session)
  "Refuse a prompt for SESSION when its thread moves away or is gone."
  (let ((move (t3-shell-requests--handoff session)))
    (when (member (alist-get 'state move) '("departing" "departed"))
      (user-error "This thread %s %s; your text was not sent"
                  (if (equal "departed" (alist-get 'state move)) "continues on" "is moving to") (alist-get 'label move)))))

(defun t3-shell-requests-move-block (session)
  "The notice of a move of SESSION's thread, or nil.
It stands above the prompt, as stock's ThreadHandoffBanner does."
  (let* ((move (t3-shell-requests--handoff session)) (label (alist-get 'label move))
         (origin (alist-get 'linkOrigin (t3-shell-session-row session)))
         (cancel (lambda (done)
                   (t3-shell-requests--answer session "cancel-handoff" `((handoffId . ,(alist-get 'handoffId move))) done)))
         (block (lambda (text face &rest buttons)
                  (concat (propertize (concat "  " text) 'face face) "\n"
                          (if (remq nil buttons) (concat "  " (string-join (remq nil buttons) "  ") "\n") "") "\n"))))
    (pcase (alist-get 'state move)
      ("pending" (funcall block (format "⇄ Moving to %s when this turn ends. A message keeps it here." label) 't3-shell-dim
                          (t3-shell-ui-button "Keep it here" (lambda () (funcall cancel "The thread stays here")))))
      ("departing" (funcall block (format "⇄ Moving to %s…" label) 't3-shell-dim))
      ("departed"
       (let ((env (seq-find (lambda (env) (equal (alist-get 'environmentId move) (t3-shell-env-id env))) (t3-shell-connected-environments))))
         (funcall block (concat (format "⇄ This thread continues on %s. This copy is read-only." label)
                                (if env "" (substitute-command-keys "  (\\[t3-shell-connect] connects to that machine)")))
                  'warning
                  (and env (t3-shell-ui-button (concat "Open on " label)
                                               (lambda () (t3-shell-open-thread env (alist-get 'threadId move) t)))))))
      ("failed" (funcall block (format "✗ Could not move to %s: %s" label (alist-get 'lastError move)) 't3-shell-failed
                         (t3-shell-ui-button "Try again" #'t3-shell-move-thread)
                         (t3-shell-ui-button "Dismiss" (lambda () (funcall cancel "Dismissed")))))
      ;; Stock's threadAwaitsAdoption: moved here over a link below full access.
      ((guard (and origin (string-prefix-p "thread:import:" (or (t3-shell-session-thread-id session) ""))
                   (not (equal "full-access" (alist-get 'access origin)))
                   (not (t3-shell-truthy (alist-get 'adopted origin)))))
       (funcall block (format "⇄ Moved here from %s over a limited link: its agent can change only what that machine started here."
                              (alist-get 'label origin))
                't3-shell-dim
                (t3-shell-ui-button "Make it a normal thread"
                                    (lambda () (t3-shell-requests--answer session "adopt-handoff" nil "This is a normal thread now"))))))))

;;;; Signing in to an MCP server

(defun t3-shell-requests-mcp-sign-in (server provider-thread &optional thread then)
  "Sign in to MCP SERVER for the agent session PROVIDER-THREAD.
THREAD is the id of its thread; a fork also shows the notices of its source.
THEN is called once signed in.
Open its page in a browser.  When the browser runs on another machine than the
agent, the last page it opens does not load; its address, pasted here, ends the
sign-in."
  (let ((session (t3-shell-requests--session)) (target `((server . ,server) (providerThreadId . ,provider-thread)
                                                           ,@(and thread `((itemThreadId . ,thread))))))
    (t3-shell-session-call
     session "mcp-sign-in" target
     (lambda (result failure)
       (let ((url (t3-shell-string (alist-get 'authorizationUrl result))))
         (cond (failure (message "T3: %s" failure))
               ((not url) (t3-shell-requests--mcp-signed-in session target result then)
                (message "Already signed in to %s" server))
               (t (t3-shell--continue-later #'t3-shell-requests--finish-mcp-sign-in session target url then))))))))

(defun t3-shell-requests--mcp-signed-in (session target result then)
  "Remember RESULT of SESSION's sign-in to TARGET, show it and call THEN."
  (puthash (cons (or (alist-get 'itemThreadId target) (t3-shell-session-thread-id session)) (alist-get 'server target))
           (or (t3-shell-time (alist-get 'signedInAt result)) (current-time))
           t3-shell-ui--mcp-signed-in)
  (when (t3-shell-session-live-p session)
    (with-current-buffer (t3-shell-session-buffer session) (t3-shell-rerender)))
  (when then (funcall then)))

(defun t3-shell-requests--finish-mcp-sign-in (session target url &optional then)
  "Open URL, then end SESSION's sign-in to TARGET with the address it led to.
Call THEN once signed in."
  (browse-url url)
  ;; The address carries a code: keep it out of the history.
  (let ((address (let ((history-add-new-input nil))
                   (string-trim (read-string "Approve in the browser, then paste the address of the page it ends on: ")))))
    (when (string-empty-p address) (user-error "Not signed in; the button starts over"))
    (t3-shell-session-call session "mcp-sign-in-complete" `(,@target (callbackUrl . ,address))
                           (lambda (result failure)
                             (unless failure (t3-shell-requests--mcp-signed-in session target result then))
                             (message "T3: %s" (or failure (format "Signed in to %s" (alist-get 'server target))))))))

(provide 't3-shell-requests)
;;; t3-shell-requests.el ends here
