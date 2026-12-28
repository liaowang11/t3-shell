;;; t3-shell-output.el --- T3 Shell: live output of a command -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Stock's command output panel (CommandOutputPanel in the item inspector): the server streams
;; a command's output while it runs, and the panel subscribes only while it is open.  Here
;; `t3-shell-command-output' on a command row opens a buffer that follows the output; killing
;; the buffer ends the subscription.

;;; Code:

(require 'ansi-color)
(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 't3-shell-client)
(require 't3-shell-markdown)
(require 't3-shell-session)

(declare-function t3-shell-row-at-point "t3-shell-lifecycle")
(declare-function t3-shell-buffer-session "t3-shell")

(defvar t3-shell-output--views (make-hash-table :test #'equal)
  "Subscription id to its output buffer.")

(defvar t3-shell-output--counter 0)

(defvar-local t3-shell-output--env nil)
(defvar-local t3-shell-output--key nil "The original environment id, thread and item.")
(defvar-local t3-shell-output--subscription nil)
(defvar-local t3-shell-output--state nil "Nil while watching, else disconnected, failed or finished.")

(defun t3-shell-output--update (subscription frame)
  "Show FRAME (running, text, truncated, error) in SUBSCRIPTION's buffer."
  (when-let* ((buffer (gethash subscription t3-shell-output--views))
              ((buffer-live-p buffer))
              ((not (eq (buffer-local-value 't3-shell-output--state buffer) 'disconnected))))
    (with-current-buffer buffer
      (let ((inhibit-read-only t)
            (follow (= (point) (point-max)))
            (offset (point))
            ;; Erasing moves every window to the top: put each back, or at the end if it was there.
            (windows (mapcar (lambda (window)
                               (list window (window-point window) (window-start window)
                                     (= (window-point window) (point-max))))
                             (get-buffer-window-list buffer nil t)))
            (text (alist-get 'text frame)))
        (setq t3-shell-output--state
              (cond ((alist-get 'error frame) 'failed)
                    ((eq (alist-get 'running frame) :false) 'finished))
              header-line-format
              (if-let* ((failure (alist-get 'error frame)))
                  (concat " " (string-replace "%" "%%" failure))
                (concat (if (eq (alist-get 'running frame) t) " Command running" " Command finished")
                        (if (eq (alist-get 'truncated frame) t) " · older output omitted" ""))))
        (when (stringp text)
          (erase-buffer)
          (insert (t3-shell-ui-terminal-text text))
          (goto-char (if follow (point-max) (min offset (point-max))))
          (pcase-dolist (`(,window ,point ,start ,at-end) windows)
            (if at-end
                (set-window-point window (point-max))
              (set-window-start window (min start (point-max)) t)
              (set-window-point window (min point (point-max))))))))))

(defun t3-shell-output--on-event (_env frame)
  (when (equal (alist-get 'event frame) "command-output")
    (t3-shell-output--update (alist-get 'subscriptionId frame) frame)))

(defun t3-shell-output--unwatch ()
  "Retire the current buffer's subscription."
  (remhash t3-shell-output--subscription t3-shell-output--views)
  (when (and (not (eq t3-shell-output--state 'disconnected))
             (t3-shell-env-ready-p t3-shell-output--env)
             (equal (car t3-shell-output--key) (t3-shell-env-id t3-shell-output--env)))
    (t3-shell-request t3-shell-output--env "unwatch-command-output"
                      `((subscriptionId . ,t3-shell-output--subscription)) #'ignore)))

(defun t3-shell-output--sync ()
  "Follow the current buffer's command only on its original environment."
  (pcase-let ((env t3-shell-output--env)
              (`(,original ,thread ,id) t3-shell-output--key))
    (cond
     ((eq t3-shell-output--state 'finished))
     ((or (not (t3-shell-env-ready-p env)) (not (equal original (t3-shell-env-id env))))
      (setq t3-shell-output--state 'disconnected
            header-line-format " Command output disconnected"))
     ((or (null t3-shell-output--subscription) t3-shell-output--state)
      ;; A fresh id keeps late replies and frames from the old watch out.
      (when t3-shell-output--subscription (t3-shell-output--unwatch))
      (let ((subscription (format "output-%d" (cl-incf t3-shell-output--counter))))
        (setq t3-shell-output--subscription subscription
              t3-shell-output--state nil
              header-line-format " Waiting for T3 command output…")
        (puthash subscription (current-buffer) t3-shell-output--views)
        (t3-shell-request env "watch-command-output"
                          `((subscriptionId . ,subscription) (threadId . ,thread) (itemId . ,id))
                          (lambda (_ failure)
                            (when failure (t3-shell-output--update subscription `((error . ,failure)))))))))))

(defun t3-shell-output--on-state (env)
  "Restore watches after ENV finishes its handshake."
  (dolist (buffer (hash-table-values t3-shell-output--views))
    (when (and (buffer-live-p buffer) (eq env (buffer-local-value 't3-shell-output--env buffer)))
      (with-current-buffer buffer (t3-shell-output--sync)))))

(add-hook 't3-shell-client-event-functions #'t3-shell-output--on-event)
(add-hook 't3-shell-client-state-functions #'t3-shell-output--on-state)

(defun t3-shell-output--fold-id ()
  "The item id of the tool fragment whose body or header line holds point.
The fragment's fold key is \"i:ID\"."
  (let* ((tool (lambda (key) (and (stringp key) (string-prefix-p "i:" key) key)))
         (key (or (funcall tool (get-text-property (point) 't3-shell-fold-body))
                  (save-excursion
                    (let ((end (line-end-position)) found)
                      (goto-char (line-beginning-position))
                      (while (and (not found) (< (point) end))
                        (or (setq found (funcall tool (get-text-property (point) 't3-shell-fold)))
                            (goto-char (next-single-property-change (point) 't3-shell-fold nil end))))
                      found)))))
    (and key (substring key 2))))

(defun t3-shell-output--tool-row (session)
  "SESSION's visible row for the tool fragment at point, else the row at point."
  (or (when-let* ((id (t3-shell-output--fold-id)))
        (seq-find (lambda (row) (equal id (alist-get 'id (alist-get 'item row))))
                  (alist-get 'visibleTurnItems (t3-shell-session-projection session))))
      (t3-shell-row-at-point)))

(defun t3-shell-command-output ()
  "Follow the output of the command at point as the server streams it.
This is stock's output panel."
  (interactive nil t3-shell-mode)
  (let* ((session (or (and (derived-mode-p 't3-shell-mode) (t3-shell-buffer-session (current-buffer)))
                      (user-error "Open a T3 shell first")))
         (row (t3-shell-output--tool-row session))
         (item (alist-get 'item row))
         (id (alist-get 'id item)))
    (unless (and id (equal (alist-get 'type item) "command_execution"))
      (user-error "Point is not on a command"))
    (let* ((env (t3-shell-session-env session))
           (thread (or (alist-get 'sourceThreadId row) (t3-shell-session-thread-id session)))
           (key (list (or (t3-shell-session-env-id session) (t3-shell-env-id env)) thread id))
           (buffer (seq-find (lambda (view) (and (buffer-live-p view)
                                                  (eq env (buffer-local-value 't3-shell-output--env view))
                                                  (equal key (buffer-local-value 't3-shell-output--key view))))
                             (hash-table-values t3-shell-output--views))))
      (unless buffer
        (unless (and (t3-shell-env-ready-p env) (equal (car key) (t3-shell-env-id env)))
          (user-error "Command output disconnected"))
        (let ((command (or (t3-shell-string (t3-shell-ui-command-text (alist-get 'input item))) "command")))
          (setq buffer (generate-new-buffer (format "*T3 Output: %s*" (truncate-string-to-width command 40 nil nil "…")))))
        (with-current-buffer buffer
          (special-mode)
          ;; Only the thread knows how to open a file on its machine.
          (setq-local t3-shell-markdown-link-function
                      (let ((shell (t3-shell-session-buffer session)))
                        (lambda (dest)
                          (unless (buffer-live-p shell) (user-error "The shell of this command is closed"))
                          (with-current-buffer shell
                            (t3-shell-markdown-follow-destination dest)))))
          (setq t3-shell-output--env env t3-shell-output--key key)
          (add-hook 'kill-buffer-hook #'t3-shell-output--unwatch nil t)))
      (with-current-buffer buffer (t3-shell-output--sync))
      (pop-to-buffer buffer))))

(provide 't3-shell-output)
;;; t3-shell-output.el ends here
