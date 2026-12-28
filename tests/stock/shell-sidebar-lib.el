;;; shell-sidebar-lib.el --- Helpers for the T3 Shell sidebar scenarios -*- lexical-binding: t; -*-
;; Not a scenario: run-all.sh skips files ending in -lib.el.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-sidebar)
;; Scenarios below exercise the split attention/completed layout, with every section open.
(setq t3-shell-sidebar-layout 'sections t3-shell-sidebar-folded-sections nil)

(defun t3-sidebar-test-goto (sidebar title)
  "Put point on the sidebar row titled TITLE; return the position or nil."
  (with-current-buffer sidebar
    (goto-char (point-min))
    (when-let* ((match (text-property-search-forward
                        't3-shell-sidebar-row title
                        (lambda (title entry) (and entry (equal title (alist-get 'title (cdr entry))))))))
      (goto-char (prop-match-beginning match)))))

(defun t3-sidebar-test-section (sidebar title)
  "The section or group key the row TITLE is listed under, or nil when it is not listed."
  (with-current-buffer sidebar
    (save-excursion
      (when (t3-sidebar-test-goto sidebar title)
        (if (eq t3-shell-sidebar--view 'sections)
            ;; The pinned threads have no heading.
            (cadr (assoc (get-text-property (point) 't3-shell-sidebar-row) (t3-shell-sidebar--display-places)))
          (t3-shell-sidebar--goto-header))))))

(defun t3-sidebar-test-in (sidebar title fn)
  "Call FN in SIDEBAR with point on TITLE's row."
  (with-current-buffer sidebar
    (unless (t3-sidebar-test-goto sidebar title) (error "%S is not in the sidebar" title))
    (funcall fn)))

(defun t3-sidebar-test-wait-section (sidebar title section &optional seconds)
  (t3-shell-test-wait (format "%s under %s" title section)
                      (lambda () (eq section (t3-sidebar-test-section sidebar title)))
                      (or seconds 30)))

(provide 'shell-sidebar-lib)
