;;; t3-shell-menu-unit.el --- Command map, menu bar and context menu -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 't3-shell)
(require 't3-shell-viewport)
(require 't3-shell-sidebar)
(require 't3-shell-projects)
(require 't3-shell-menu)

(defmacro t3-menu-test--in-shell (&rest body)
  `(let* ((t3-shell--sessions nil)
          (t3-shell--environments (make-hash-table :test #'equal))
          (env (t3-shell-env--make :url "https://a.invalid" :id "env1" :name "a" :state 'connected)))
     (puthash "https://a.invalid" env t3-shell--environments)
     (cl-letf (((symbol-function 't3-shell-request) #'ignore))
       (let ((shell (t3-shell--session-buffer (t3-shell-make-session env nil '(:project-id "p1")))))
         (unwind-protect (with-current-buffer shell ,@body) (kill-buffer shell))))))

(ert-deftest t3-shell-command-map-commands-exist ()
  "Every key runs a command, and the map can be bound by its quoted name."
  (let ((count 0))
    (map-keymap (lambda (_key def) (cl-incf count) (should (commandp (if (consp def) (cdr def) def))))
                t3-shell-command-map)
    (should (>= count 10)))
  (let ((map (make-sparse-keymap)))
    (keymap-set map "C-c t" 't3-shell-command-map)
    (should (eq #'t3-shell-switch (keymap-lookup map "C-c t s")))))

(ert-deftest t3-shell-menu-offers-the-actions ()
  "The menu has the actions' headings, labels and keys, and runs what it shows."
  (t3-menu-test--in-shell
   (let* ((map (t3-shell-menu--filter nil)) labels keys)
     (map-keymap (lambda (_event group)
                   (map-keymap (lambda (_e item) (push (nth 1 item) labels)
                                 (push (plist-get (cdddr item) :keys) keys))
                               (nth 2 group)))
                 map)
     (should (equal (sort (mapcar #'car (t3-shell-actions--choices)) #'string<) (sort labels #'string<)))
     (should (member "C-c C-v" keys)))
   (let (ran)
     (cl-letf (((symbol-function 't3-shell-set-model) (lambda () (interactive) (setq ran (point)))))
       (t3-shell-menu--run 't3-shell-set-model (point-min))
       (should (eql ran (point-min)))))))

(ert-deftest t3-shell-menu-in-every-t3-buffer ()
  (dolist (map (list t3-shell-mode-map t3-shell-viewport-view-mode-map t3-shell-viewport-compose-mode-map
                     t3-shell-sidebar-mode-map t3-shell-projects-mode-map))
    (should (lookup-key map [menu-bar t3-shell])))
  (t3-menu-test--in-shell (should (memq #'t3-shell-menu-context context-menu-functions))))

(ert-deftest t3-shell-menu-survives-an-error ()
  (cl-letf (((symbol-function 't3-shell-actions--choices) (lambda () (error "No session"))))
    (should (keymapp (t3-shell-menu--filter nil)))))

(ert-deftest t3-shell-menu-context-runs-at-the-click ()
  (t3-menu-test--in-shell
   (save-window-excursion
     (set-window-buffer (selected-window) (current-buffer))
     (goto-char (point-max))
     (let* ((menu (t3-shell-menu-context (make-sparse-keymap) `(mouse-3 (,(selected-window) 3 (0 . 0) 0)))) names)
       (map-keymap (lambda (_e item) (push (nth 1 item) names)) menu)
       (should (member "Destination and model" names))
       (should (= (point) (point-max)))))))

(provide 't3-shell-menu-unit)
;;; t3-shell-menu-unit.el ends here
