;;; t3-shell-desktop.el --- Reopen shells after a restart -*- lexical-binding: t; -*-

;;; Commentary:

;; With `desktop-save-mode', the thread shells open when Emacs exits come back
;; in their windows.  T3 keeps the threads, so only the thread id, the server and
;; how to sign in there (never the secret) are saved.  A restored shell waits for
;; its server: it loads once you connect.
;; Unsent drafts have no thread and are not restored here.

;;; Code:

(require 't3-shell)

(defvar desktop-buffer-mode-handlers)

(defun t3-shell-desktop-save (_directory)
  "What `desktop-save' keeps of this shell: its server and thread, or nil."
  (when-let* ((session t3-shell--session)
              (thread (t3-shell-session-thread-id session))
              (env (t3-shell-session-env session)))
    (list :url (t3-shell-env-url env) :name (t3-shell-env-name env)
          :auth (t3-shell-env-auth-mode env) :client-label (t3-shell-env-client-label env)
          :environment (or (t3-shell-session-env-id session) (t3-shell-env-id env))
          :thread thread)))

;;;###autoload
(defun t3-shell-desktop-restore (_file _name saved)
  "Return a shell for the thread SAVED by `t3-shell-desktop-save', or nil.
Its thread loads when the server is connected."
  (when-let* ((url (plist-get saved :url)) (thread (plist-get saved :thread)))
    (let* ((env (or (t3-shell-env-by-url url)
                    (puthash (t3-shell--environment-key url)
                             (t3-shell-env--make :url url :name (plist-get saved :name)
                                                 :auth-mode (or (plist-get saved :auth) 'bearer)
                                                 :client-label (plist-get saved :client-label))
                             t3-shell--environments)))
           (known (t3-shell-find-session env thread)))
      (cond
       (known (t3-shell--session-buffer known))
       ((t3-shell-env-ready-p env) (t3-shell-open-thread env thread))
       (t (let ((session (t3-shell-make-session env thread)))
            ;; As after a lost connection: connecting reopens it, on this server only.
            (setf (t3-shell-session-env-id session) (plist-get saved :environment)
                  (t3-shell-session-lost session) t)
            (t3-shell--session-buffer session)))))))

;;;###autoload
(with-eval-after-load 'desktop
  (add-to-list 'desktop-buffer-mode-handlers '(t3-shell-mode . t3-shell-desktop-restore)))

(defun t3-shell-desktop--setup ()
  (setq-local desktop-save-buffer #'t3-shell-desktop-save))

(add-hook 't3-shell-mode-hook #'t3-shell-desktop--setup)
(dolist (buffer (t3-shell-buffers))
  (with-current-buffer buffer (t3-shell-desktop--setup)))

(provide 't3-shell-desktop)
;;; t3-shell-desktop.el ends here
