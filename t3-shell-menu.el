;;; t3-shell-menu.el --- Command keymap, menu bar and context menu -*- lexical-binding: t; -*-

;;; Commentary:

;; `t3-shell-command-map' holds the commands worth reaching from any buffer.
;; T3 Shell binds it to nothing; give it a key of your own:
;;
;;   (keymap-global-set "C-c t" 't3-shell-command-map)
;;
;; The T3 menu and the right-click menu of T3 Shell's buffers are built from the
;; same table as `t3-shell-actions', so all three offer the same things.

;;; Code:

(require 'easymenu)
(require 't3-shell-actions)

(autoload 't3-shell-sidebar "t3-shell-sidebar" nil t)
(autoload 't3-shell-sidebar-dispatch "t3-shell-sidebar" nil t)

(defvar-keymap t3-shell-command-map
  :doc "T3 Shell commands for any buffer.  Bind it to a key of your own."
  "t" (cons "shell" #'t3-shell)
  "o" (cons "show or hide shell" #'t3-shell-toggle)
  "n" (cons "new draft" #'t3-shell-new-thread)
  "s" (cons "switch thread" #'t3-shell-switch)
  "b" (cons "sidebar" #'t3-shell-sidebar)
  "p" (cons "projects" #'t3-shell-projects-index)
  "a" (cons "needs you" #'t3-shell-sidebar-jump-to-attention)
  "f" (cons "search messages" #'t3-shell-recall)
  "i" (cons "insert context" #'t3-shell-insert-context)
  "d" (cons "dispatch prompt" #'t3-shell-sidebar-dispatch)
  "c" (cons "connections" #'t3-shell-connections)
  "." (cons "actions" #'t3-shell-actions))
;; The symbol is a prefix command too, so a quoted binding can be autoloaded.
(fset 't3-shell-command-map t3-shell-command-map)
;;;###autoload (autoload 't3-shell-command-map "t3-shell-menu" nil nil 'keymap)

;;;###autoload
(defun t3-shell-new-thread ()
  "Start a new draft for the current directory's project.
This is \\[universal-argument] \\[t3-shell]."
  (interactive)
  (t3-shell '(4)))

;;;; Menus

(defun t3-shell-menu--run (command position)
  "Run COMMAND from a menu, at buffer POSITION when it is non-nil."
  (when position (goto-char position))
  (call-interactively (t3-shell-actions--command command)))

(defun t3-shell-menu--items (&optional position)
  "The current buffer's actions as `easy-menu' submenus, one per heading.
Each runs at POSITION when it is non-nil."
  (mapcar (lambda (group)
            (cons (or (car group) "Other")
                  (mapcar (pcase-lambda (`(,label ,command ,shortcut))
                            (vector label `(t3-shell-menu--run ',command ,position)
                                    :keys (if-let* ((key (t3-shell-actions--key (or shortcut command))))
                                              (key-description key)
                                            "")))
                          (cdr group))))
          (seq-group-by #'t3-shell-actions--group (t3-shell-actions--choices))))

(defun t3-shell-menu--filter (_map)
  "Build the T3 menu for the current buffer when it opens."
  (easy-menu-filter-return
   ;; An error here would break the whole menu bar.
   (condition-case err (t3-shell-menu--items)
     (error (list (vector (format "Not available: %s" (error-message-string err)) #'ignore :active nil))))))

(defun t3-shell-menu-context (menu click)
  "Add the T3 actions for the text at CLICK to the context MENU."
  (with-current-buffer (window-buffer (posn-window (event-end click)))
    (let ((position (posn-point (event-end click))))
      (when (integer-or-marker-p position)
        (save-excursion
          (goto-char position)
          (define-key-after menu [t3-shell-separator] menu-bar-separator)
          (dolist (group (t3-shell-menu--items position))
            (define-key-after menu (vector (intern (concat "t3-shell-" (car group))))
              `(menu-item ,(car group) ,(easy-menu-create-menu (car group) (cdr group)))))))))
  menu)

(defun t3-shell-menu--setup ()
  "Give this buffer the T3 context menu."
  (add-hook 'context-menu-functions #'t3-shell-menu-context 90 t))

(defun t3-shell-menu--install (map hook)
  "Add the T3 menu to MAP and its context menu through mode HOOK."
  (define-key map [menu-bar t3-shell]
              `(menu-item "T3" ,(make-sparse-keymap "T3") :filter t3-shell-menu--filter))
  (add-hook hook #'t3-shell-menu--setup))

(t3-shell-menu--install t3-shell-mode-map 't3-shell-mode-hook)
(defvar t3-shell-viewport-view-mode-map)
(defvar t3-shell-viewport-compose-mode-map)
(defvar t3-shell-sidebar-mode-map)
(defvar t3-shell-projects-mode-map)
(with-eval-after-load 't3-shell-viewport
  (t3-shell-menu--install t3-shell-viewport-view-mode-map 't3-shell-viewport-view-mode-hook)
  (t3-shell-menu--install t3-shell-viewport-compose-mode-map 't3-shell-viewport-compose-mode-hook))
(with-eval-after-load 't3-shell-sidebar
  (t3-shell-menu--install t3-shell-sidebar-mode-map 't3-shell-sidebar-mode-hook))
(with-eval-after-load 't3-shell-projects
  (t3-shell-menu--install t3-shell-projects-mode-map 't3-shell-projects-mode-hook))
(dolist (buffer (t3-shell-buffers))
  (with-current-buffer buffer (t3-shell-menu--setup)))

(provide 't3-shell-menu)
;;; t3-shell-menu.el ends here
