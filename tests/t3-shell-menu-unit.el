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

(defun t3-menu-test--items (menu)
  "The commands of MENU's submenus as (LABEL COMMAND . PROPERTIES)."
  (let (items)
    (map-keymap (lambda (_event group)
                  (when (keymapp (nth 2 group))
                    (map-keymap (lambda (_e item) (push (cdr item) items)) (nth 2 group))))
                menu)
    items))

(defun t3-menu-test--check-keys (menu)
  "Check that each item of MENU finds this buffer's key for its command, from any buffer."
  (let ((items (t3-menu-test--items menu)) (choices (t3-shell-actions--choices)) (keys 0))
    (should (equal (sort (mapcar #'car choices) #'string<) (sort (mapcar #'car items) #'string<)))
    (pcase-dolist (`(,label ,command ,shortcut) choices)
      (let ((key (t3-shell-actions--key (or shortcut command))))
        (when key (cl-incf keys))
        (should (equal (cons label (if key (key-description key) ""))
                       (cons label (with-temp-buffer (funcall (plist-get (cddr (assoc label items)) :keys))))))))
    (should (> keys 5))))

(ert-deftest t3-shell-menu-offers-the-actions ()
  "The menu has the actions' headings, labels and keys, and runs what it shows."
  (t3-menu-test--in-shell
   (let ((menu (t3-shell-menu--filter nil)) headings)
     (map-keymap (lambda (_event group) (push (nth 1 group) headings)) menu)
     (should (equal (nreverse headings)
                    (seq-uniq (mapcar (lambda (choice) (or (t3-shell-actions--group choice) "Other"))
                                      (t3-shell-actions--choices)))))
     (t3-menu-test--check-keys menu)
     (let (ran)
       (cl-letf (((symbol-function 't3-shell-set-model) (lambda () (interactive) (setq ran t))))
         (call-interactively (cadr (assoc (car (rassoc '(t3-shell-set-model) (t3-shell-actions--choices)))
                                          (t3-menu-test--items menu)))))
       (should ran)))
   ;; Compose and view pages reach the thread commands through a prefix.
   (with-current-buffer (t3-shell-viewport-view) (t3-menu-test--check-keys (t3-shell-menu--filter nil)))
   (with-current-buffer (t3-shell-viewport-buffer (current-buffer) t)
     (t3-shell-viewport-reply)
     (should (derived-mode-p 't3-shell-viewport-compose-mode))
     (t3-menu-test--check-keys (t3-shell-menu--filter nil)))))

(ert-deftest t3-shell-menu-finds-keys-only-when-shown ()
  "Emacs builds the menu at every update of the menu bar, so that must stay cheap."
  (t3-menu-test--in-shell
   (let* ((lookups 0) (find (symbol-function 't3-shell-thread-key)))
     (cl-letf (((symbol-function 't3-shell-thread-key) (lambda (command) (cl-incf lookups) (funcall find command))))
       (let ((menu (t3-shell-menu--filter nil)))
         (should (= 0 lookups))
         (funcall (plist-get (cddar (t3-menu-test--items menu)) :keys))
         (should (= 1 lookups)))))))

(ert-deftest t3-shell-menu-shows-no-key-once-its-buffer-is-gone ()
  (let ((item (t3-menu-test--in-shell (car (t3-menu-test--items (t3-shell-menu--filter nil))))))
    (should (equal "" (funcall (plist-get (cddr item) :keys))))))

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
       (should (member "Project and model" names))
       (should (= (point) (point-max)))
       (t3-menu-test--check-keys menu)
       (let ((label (car (rassoc '(t3-shell-set-model) (t3-shell-actions--choices)))) ran)
         (cl-letf (((symbol-function 't3-shell-set-model) (lambda () (interactive) (setq ran (point)))))
           (call-interactively (cadr (assoc label (t3-menu-test--items menu)))))
         (should (eql ran 3)))))))

(provide 't3-shell-menu-unit)
;;; t3-shell-menu-unit.el ends here
