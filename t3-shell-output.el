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
(require 't3-shell-session)

(declare-function t3-shell-row-at-point "t3-shell-lifecycle")
(declare-function t3-shell-buffer-session "t3-shell")

(defvar t3-shell-output--views (make-hash-table :test #'equal)
  "Subscription id to its output buffer.")

(defvar t3-shell-output--counter 0)

(defvar-local t3-shell-output--key nil "The thread and item a command output buffer follows.")

(defun t3-shell-output--update (subscription frame)
  "Show FRAME (running, text, truncated, error) in SUBSCRIPTION's buffer."
  (when-let* ((buffer (gethash subscription t3-shell-output--views))
              ((buffer-live-p buffer)))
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
        (setq header-line-format
              (or (alist-get 'error frame)
                  (concat (if (eq (alist-get 'running frame) t) "Command running" "Command finished")
                          (if (eq (alist-get 'truncated frame) t) " · older output omitted" ""))))
        (when (stringp text)
          (erase-buffer)
          (insert (ansi-color-apply text))
          (goto-char (if follow (point-max) (min offset (point-max))))
          (pcase-dolist (`(,window ,point ,start ,at-end) windows)
            (if at-end
                (set-window-point window (point-max))
              (set-window-start window (min start (point-max)) t)
              (set-window-point window (min point (point-max))))))))))

(defun t3-shell-output--on-event (_env frame)
  (when (equal (alist-get 'event frame) "command-output")
    (t3-shell-output--update (alist-get 'subscriptionId frame) frame)))

(add-hook 't3-shell-client-event-functions #'t3-shell-output--on-event)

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

;;;###autoload
(defun t3-shell-command-output ()
  "Follow the output of the command at point as the server streams it.
This is stock's output panel."
  (interactive)
  (let* ((session (or (t3-shell-buffer-session (current-buffer)) (user-error "Not a T3 Shell buffer")))
         (row (t3-shell-output--tool-row session))
         (item (alist-get 'item row))
         (id (alist-get 'id item)))
    (unless (and id (equal (alist-get 'type item) "command_execution"))
      (user-error "Point is not on a command"))
    (let* ((env (t3-shell-session-env session))
           (thread (or (alist-get 'sourceThreadId row) (t3-shell-session-thread-id session)))
           (key (list (t3-shell-env-url env) thread id))
           (existing (seq-find (lambda (buffer) (and (buffer-live-p buffer)
                                                     (equal key (buffer-local-value 't3-shell-output--key buffer))))
                               (hash-table-values t3-shell-output--views))))
      (if existing (pop-to-buffer existing)
        (let* ((subscription (format "output-%d" (cl-incf t3-shell-output--counter)))
               (command (or (t3-shell-string (alist-get 'input item)) "command"))
               (buffer (generate-new-buffer (format "*T3 Output: %s*" (truncate-string-to-width command 40 nil nil "…")))))
          (with-current-buffer buffer
            (special-mode)
            (setq-local t3-shell-output--key key)
            (setq header-line-format "Waiting for T3 command output…")
            (add-hook 'kill-buffer-hook
                      (lambda ()
                        (remhash subscription t3-shell-output--views)
                        (when (eq (t3-shell-env-state env) 'connected)
                          (t3-shell-request env "unwatch-command-output" `((subscriptionId . ,subscription)))))
                      nil t))
          (puthash subscription buffer t3-shell-output--views)
          (t3-shell-request env "watch-command-output"
                            `((subscriptionId . ,subscription) (threadId . ,thread) (itemId . ,id))
                            (lambda (_ failure)
                              (when failure (t3-shell-output--update subscription `((error . ,failure))))))
          (pop-to-buffer buffer)
          buffer)))))

(provide 't3-shell-output)
;;; t3-shell-output.el ends here
