;;; t3-shell-dashboard-unit.el --- Host-bound views: reads and JSON saves -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-dashboard-unit.el -f ert-run-tests-batch-and-exit
;; Usage, scheduled tasks, settings and forge all read and save through these two paths.
(require 'ert)
(require 't3-shell-dashboard)

(defmacro t3-shell-dashboard-unit--with-view (&rest body)
  "Run BODY in a view bound to the connected host `env'.
Requests are recorded in `requests' as (METHOD PARAMS CALLBACK), newest first."
  (declare (indent 0))
  `(let ((env (t3-shell-env--make :url "https://one.invalid" :name "One" :id "one" :state 'connected))
         (requests nil))
     (with-temp-buffer
       (special-mode)
       (setq t3-shell-dashboard--env env t3-shell-dashboard--id "one")
       (cl-letf (((symbol-function 't3-shell-request)
                  (lambda (_env method params callback &rest _) (push (list method params callback) requests))))
         ,@body))))

(ert-deftest t3-shell-dashboard-read-renders-only-the-latest-reply ()
  (t3-shell-dashboard-unit--with-view
    (let (rendered)
      (t3-shell-dashboard-read "usage" '((n . 1)) (lambda (r) (push r rendered)))
      (t3-shell-dashboard-read "usage" '((n . 2)) (lambda (r) (push r rendered)))
      (should (equal '((n . 2)) (nth 1 (car requests))))
      ;; The newer reply renders; the older one, arriving late, does not.
      (funcall (nth 2 (car requests)) 'new nil)
      (funcall (nth 2 (cadr requests)) 'old nil)
      (should (equal '(new) rendered))
      (should-not mode-line-process))))

(ert-deftest t3-shell-dashboard-read-failure-keeps-rows-and-never-renders ()
  (t3-shell-dashboard-unit--with-view
    (let (rendered)
      (cl-letf (((symbol-function 'message) #'ignore))
        ;; An empty view says why it is empty.
        (t3-shell-dashboard-read "usage" nil (lambda (r) (push r rendered)))
        (funcall (nth 2 (car requests)) nil "Boom")
        (should (equal "Boom\n" (buffer-string)))
        (should (equal " Refresh failed" mode-line-process))
        ;; A view with rows keeps them.
        (let ((inhibit-read-only t)) (erase-buffer) (insert "Old rows\n"))
        (t3-shell-dashboard-read "usage" nil (lambda (r) (push r rendered)))
        (funcall (nth 2 (car requests)) nil "Boom")
        (should (equal "Old rows\n" (buffer-string)))
        ;; A reply after the server at this URL changed identity is a failure too.
        (t3-shell-dashboard-read "usage" nil (lambda (r) (push r rendered)))
        (setf (t3-shell-env-id env) "replacement")
        (let ((inhibit-read-only t)) (erase-buffer))
        (funcall (nth 2 (car requests)) 'result nil)
        (should (equal "Server identity changed\n" (buffer-string))))
      (should-not rendered))))

(ert-deftest t3-shell-dashboard-read-refuses-a-host-that-is-not-ready ()
  (t3-shell-dashboard-unit--with-view
    (setf (t3-shell-env-state env) 'connecting)
    (should-error (t3-shell-dashboard-read "usage" nil #'ignore) :type 'user-error)
    (should-not requests)))

(defmacro t3-shell-dashboard-unit--with-editor (text &rest body)
  "Run BODY in an editor for TEXT saved with \"thing-save\" on `env'.
`successes' records the success callback's results; `confirm' answers the prompt."
  (declare (indent 1))
  `(let ((env (t3-shell-env--make :url "https://one.invalid" :name "One" :id "one" :state 'connected))
         (requests nil) (successes nil) (confirm t) editor)
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (_env method params callback &rest _) (push (list method params callback) requests)))
               ((symbol-function 'yes-or-no-p) (lambda (_) confirm))
               ((symbol-function 'message) #'ignore))
       (save-window-excursion
         (setq editor (t3-shell-dashboard-edit env "Thing" ,text "thing-save" '((id . "t1"))
                                               (lambda (r) (push r successes))))
         (unwind-protect (with-current-buffer editor ,@body)
           (when (buffer-live-p editor)
             (with-current-buffer editor (set-buffer-modified-p nil))
             (kill-buffer editor)))))))

(ert-deftest t3-shell-dashboard-save-sends-the-edited-json-once ()
  (t3-shell-dashboard-unit--with-editor "{\"a\":1}"
    (goto-char (point-min))
    (search-forward "1") (replace-match "2")
    (t3-shell-dashboard-save)
    (should (= 1 (length requests)))
    (pcase-let ((`(,method ,params ,_) (car requests)))
      (should (equal "thing-save" method))
      (should (equal 2 (gethash "a" (alist-get 'value params))))
      (should (equal "t1" (alist-get 'id params))))
    ;; While the save is in flight the editor is locked and a second save refused.
    (should buffer-read-only)
    (should-error (t3-shell-dashboard-save) :type 'user-error)
    (should (= 1 (length requests)))
    (funcall (nth 2 (car requests)) 'saved nil)
    (should-not (buffer-live-p editor))
    (should (equal '(saved) successes))))

(ert-deftest t3-shell-dashboard-save-keeps-the-editor-on-failure ()
  (t3-shell-dashboard-unit--with-editor "{\"a\":1}"
    (t3-shell-dashboard-save)
    (funcall (nth 2 (car requests)) nil "Revision conflict")
    (should (buffer-live-p editor))
    (should-not buffer-read-only)
    (should (string-search "\"a\": 1" (buffer-string)))
    (should-not successes)))

(ert-deftest t3-shell-dashboard-save-refuses-invalid-json-a-no-and-a-changed-host ()
  (t3-shell-dashboard-unit--with-editor "{\"a\":1}"
    (setq confirm nil)
    (should-error (t3-shell-dashboard-save) :type 'user-error)
    (setq confirm t)
    (goto-char (point-max)) (insert "garbage")
    (should (string-prefix-p "Invalid JSON"
                             (cadr (should-error (t3-shell-dashboard-save) :type 'user-error))))
    (delete-region (- (point-max) 7) (point-max))
    ;; An edit made while the confirmation was up is not what was confirmed.
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) (goto-char (point-max)) (insert " ") t)))
      (should (equal "The editor changed. Review it again"
                     (cadr (should-error (t3-shell-dashboard-save) :type 'user-error)))))
    (setf (t3-shell-env-id env) "replacement")
    (should-error (t3-shell-dashboard-save) :type 'user-error)
    (should-not requests)
    (should (buffer-live-p editor))))

;;;; Editor and composer buffers

(defun t3-shell-dashboard-unit--in-other-window (function)
  "Call FUNCTION from a frame of one window; return its buffer list afterwards."
  (save-window-excursion
    (delete-other-windows)
    (switch-to-buffer (get-buffer-create "*t3-unit-home*"))
    (let ((split-height-threshold 4) (window-min-height 2) (split-width-threshold nil))
      (unwind-protect
          (progn (funcall function) (mapcar (lambda (w) (buffer-name (window-buffer w))) (window-list)))
        (kill-buffer "*t3-unit-home*")))))

(ert-deftest t3-shell-dashboard-editor-gives-its-window-back ()
  "Closing the editor removes the window it opened instead of leaving another buffer there."
  (let ((env (t3-shell-env--make :url "https://one.invalid" :name "One" :id "one" :state 'connected)) reply)
    (cl-letf (((symbol-function 't3-shell-request) (lambda (_e _m _p callback &rest _) (setq reply callback)))
              ((symbol-function 'yes-or-no-p) (lambda (_) t))
              ((symbol-function 'message) #'ignore))
      (dolist (close (list #'t3-shell-dashboard-cancel
                           (lambda () (t3-shell-dashboard-save) (funcall reply nil nil))))
        (should (equal '("*t3-unit-home*")
                       (t3-shell-dashboard-unit--in-other-window
                        (lambda ()
                          (t3-shell-dashboard-edit env "Thing" "{}" "thing-save" nil)
                          (should (= 2 (length (window-list))))
                          (funcall close)))))))))

(ert-deftest t3-shell-dashboard-save-points-at-the-json-error ()
  (t3-shell-dashboard-unit--with-editor "{\"a\":1}"
    (erase-buffer) (insert "{\n  \"a\": 1,\n  \"b\" 2\n}\n") (goto-char (point-min))
    (should (string-search "line 3" (cadr (should-error (t3-shell-dashboard-save) :type 'user-error))))
    (should (= 3 (line-number-at-pos)))
    (should-not requests)
    (should (eq 't3-shell-dashboard-save (key-binding (kbd "C-x C-s"))))
    (should (string-search "\\[t3-shell-dashboard-save]" (documentation 't3-shell-dashboard-edit-mode t)))))

(ert-deftest t3-shell-dashboard-editor-asks-before-losing-edits-to-kill-buffer ()
  (t3-shell-dashboard-unit--with-editor "{\"a\":1}"
    (goto-char (point-max)) (insert " ")
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) nil))) (kill-buffer editor))
    (should (buffer-live-p editor))))

(ert-deftest t3-shell-dashboard-compose-keeps-the-text-until-it-is-accepted ()
  (let ((env (t3-shell-env--make :url "https://one.invalid" :name "One" :id "one" :state 'connected))
        (answer nil) sent done said)
    (cl-letf (((symbol-function 'message) (lambda (&rest args) (setq said (and (car args) (apply #'format args))))))
      (save-window-excursion
        (let* ((submit (lambda (text finish)
                         (unless answer (user-error "Not sent"))
                         ;; A question it asks comes before anything is sent.
                         (should-not mode-line-process)
                         (push text sent) (setq done finish)))
               (buffer (t3-shell-dashboard-compose env "Comment · one#1" "post" submit)))
          (with-current-buffer buffer
            (should (derived-mode-p 'text-mode))
            (should (string-prefix-p " C-c C-c post" (car header-line-format)))
            (should (string-suffix-p "Comment · one#1" (car header-line-format)))
            (should-error (t3-shell-dashboard-send) :type 'user-error) ; nothing written
            (insert "First line\n\nBody\n")
            (should-error (t3-shell-dashboard-send) :type 'user-error) ; answered no
            (should-not buffer-read-only)
            (setf (t3-shell-env-state env) 'disconnected)
            (should-error (t3-shell-dashboard-send) :type 'user-error)
            (setf (t3-shell-env-state env) 'connected)
            (setq answer t)
            (call-interactively (key-binding (kbd "C-c C-c")))
            (should (equal '("First line\n\nBody") sent))
            (should (equal " Sending…" mode-line-process))
            (should-error (t3-shell-dashboard-send) :type 'user-error) ; still sending
            (funcall done "Comment not acknowledged")
            (should (string-search "not acknowledged" said))
            (should-not buffer-read-only)
            ;; Asking again returns to the draft instead of starting an empty one.
            (should (eq buffer (t3-shell-dashboard-compose env "Comment · one#1" "post" submit)))
            (should (string-search "First line" (buffer-string)))
            (t3-shell-dashboard-send)
            (funcall done nil))
          (should-not (buffer-live-p buffer)))))))

(ert-deftest t3-shell-dashboard-read-shows-the-latest-error-of-an-empty-view ()
  (t3-shell-dashboard-unit--with-view
    (cl-letf (((symbol-function 'message) #'ignore))
      (dolist (failure '("First" "Second"))
        (t3-shell-dashboard-read "usage" nil #'ignore)
        (funcall (nth 2 (car requests)) nil failure))
      (should (equal "Second\n" (buffer-string)))
      ;; Once something was shown it stays.
      (t3-shell-dashboard-read "usage" nil (lambda (_) (let ((inhibit-read-only t)) (erase-buffer) (insert "Rows\n"))))
      (funcall (nth 2 (car requests)) nil nil)
      (t3-shell-dashboard-read "usage" nil #'ignore)
      (funcall (nth 2 (car requests)) nil "Third")
      (should (equal "Rows\n" (buffer-string))))))

;;;; Ergonomics: mode restriction, context server, keys

(require 't3-shell-usage)
(require 't3-shell-settings)
(require 't3-shell-scheduled)
(require 't3-shell-workflows)
(require 't3-shell-forge)
(require 't3-shell-access)
(require 't3-shell-mcp)

(defconst t3-shell-dashboard-unit--commands
  '(t3-shell-dashboard-refresh t3-shell-dashboard-save t3-shell-dashboard-cancel
    t3-shell-dashboard-send
    t3-shell-dashboard-next-row t3-shell-dashboard-previous-row
    t3-shell-usage-refresh t3-shell-usage-range t3-shell-usage-toggle-days
    t3-shell-settings-edit t3-shell-settings-refresh-provider
    t3-shell-scheduled-new t3-shell-scheduled-edit t3-shell-scheduled-toggle t3-shell-scheduled-run
    t3-shell-scheduled-delete t3-shell-scheduled-open
    t3-shell-workflows-open t3-shell-workflows-answer t3-shell-workflows-resume t3-shell-workflows-cancel t3-shell-workflows-up
    t3-shell-forge-search t3-shell-forge-filter t3-shell-forge-next-page t3-shell-forge-browse
    t3-shell-forge-detail t3-shell-forge-comment t3-shell-forge-change-state t3-shell-forge-more-comments)
  "Commands that only work in one kind of T3 view.")

(ert-deftest t3-shell-dashboard-commands-refuse-other-buffers-before-asking ()
  "Each view command names its modes and, run elsewhere, fails with a user error before any prompt."
  (with-temp-buffer
    (insert "precious text")
    (cl-letf (((symbol-function 'read-string) (lambda (&rest _) (ert-fail "Prompted")))
              ((symbol-function 'read-number) (lambda (&rest _) (ert-fail "Prompted")))
              ((symbol-function 'completing-read) (lambda (&rest _) (ert-fail "Prompted")))
              ((symbol-function 'y-or-n-p) (lambda (&rest _) (ert-fail "Prompted")))
              ((symbol-function 'yes-or-no-p) (lambda (&rest _) (ert-fail "Prompted")))
              ((symbol-function 't3-shell-request) (lambda (&rest _) (ert-fail "Requested"))))
      (dolist (command t3-shell-dashboard-unit--commands)
        (should (command-modes command))
        (should (eq 'user-error (car (should-error (call-interactively command) :type 'user-error))))))
    (should (equal "precious text" (buffer-string)))))

(ert-deftest t3-shell-dashboard-host-names-the-server-to-reconnect ()
  (t3-shell-dashboard-unit--with-view
    (setf (t3-shell-env-state env) 'disconnected)
    (should (string-search "One" (cadr (should-error (t3-shell-dashboard-host) :type 'user-error))))))

(ert-deftest t3-shell-dashboard-open-makes-its-server-the-context-and-g-reverts ()
  (let ((env (t3-shell-env--make :url "https://ctx.invalid" :name "Ctx" :id "ctx" :state 'connected))
        refreshed buffer)
    (save-window-excursion
      (unwind-protect
          (progn
            (setq buffer (t3-shell-dashboard-open env "Context test" #'t3-shell-usage-mode
                                                  (lambda () (setq refreshed t))))
            (with-current-buffer buffer
              (should (eq env (t3-shell-context-environment)))
              ;; g is special-mode's revert-buffer, which reloads through the view.
              (dolist (mode '(t3-shell-usage-mode t3-shell-settings-mode t3-shell-scheduled-mode
                              t3-shell-forge-mode t3-shell-forge-detail-mode
                              t3-shell-workflows-mode t3-shell-workflow-run-mode))
                ;; Evil's g r copies the map's own g binding before the mode first runs.
                (should (eq 'revert-buffer (lookup-key (symbol-value (intern (format "%s-map" mode))) "g")))
                (with-temp-buffer (funcall mode) (should (eq 'revert-buffer (key-binding "g")))))
              (should (eq 'revert-buffer (key-binding "g")))
              (revert-buffer)
              (should refreshed)))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest t3-shell-dashboard-views-open-on-the-context-server ()
  "Without a prefix argument a view opens on the current buffer's server; C-u offers it as the default."
  (let* ((one (t3-shell-env--make :url "https://one.invalid" :name "One" :id "one" :state 'connected))
         (two (t3-shell-env--make :url "https://two.invalid" :name "Two" :id "two" :state 'connected))
         opened offered)
    (cl-letf (((symbol-function 't3-shell-connected-environments) (lambda () (list one two)))
              ((symbol-function 't3-shell-environments) (lambda () (list one two)))
              ((symbol-function 't3-shell-dashboard-open) (lambda (env &rest _) (push env opened) (throw 'opened nil)))
              ((symbol-function 'completing-read)
               (lambda (_prompt choices _pred _req _init _hist default)
                 (setq offered default) (car (rassq one choices)))))
      (with-temp-buffer
        (setq-local t3-shell-context-environment-function (lambda () two))
        (dolist (command '(t3-shell-usage t3-shell-settings t3-shell-scheduled-tasks t3-shell-workflows
                                          t3-shell-pull-requests t3-shell-issues))
          (setq opened nil offered nil)
          (let ((current-prefix-arg nil)) (catch 'opened (call-interactively command)))
          (should (equal (list two) opened))
          (should-not offered)
          (setq opened nil)
          (let ((current-prefix-arg '(4))) (catch 'opened (call-interactively command)))
          (should (equal (list one) opened))
          (should offered))))))

(ert-deftest t3-shell-dashboard-cancel-asks-only-when-edited ()
  (t3-shell-dashboard-unit--with-editor "{\"a\":1}"
    (should (eq 't3-shell-dashboard-cancel (key-binding (kbd "C-c C-k"))))
    (should (eq t3-shell-dashboard--env (t3-shell-context-environment)))
    (goto-char (point-max)) (insert " ")
    (let (asked)
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (prompt) (setq asked prompt) nil)))
        (t3-shell-dashboard-cancel))
      (should (string-search "Thing" asked))
      (should (buffer-live-p editor))
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
        (t3-shell-dashboard-cancel))
      (should-not (buffer-live-p editor))))
  (t3-shell-dashboard-unit--with-editor "{\"a\":1}"
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) (ert-fail "Asked about an unedited buffer"))))
      (t3-shell-dashboard-cancel))
    (should-not (buffer-live-p editor))))

(ert-deftest t3-shell-dashboard-row-motion ()
  "n and p move between rows of several lines, skipping headings; the ends are user errors."
  (with-temp-buffer
    (special-mode)
    (setq t3-shell-dashboard-row-property 'row)
    (let ((inhibit-read-only t))
      (insert "Heading\n\n")
      (dolist (name '("one" "two" "three"))
        (insert (propertize (format "%s\n  detail\n" name) 'row (list name))))
      (insert "\nFooter\n"))
    (goto-char (point-min))
    (t3-shell-dashboard-next-row)
    (should (looking-at "one"))
    (t3-shell-dashboard-next-row 2)
    (should (looking-at "three"))
    (should-error (t3-shell-dashboard-next-row) :type 'user-error)
    (forward-line 1)                    ; inside "three"
    (t3-shell-dashboard-previous-row)
    (should (looking-at "two"))
    (t3-shell-dashboard-previous-row)
    (should (looking-at "one"))
    (should-error (t3-shell-dashboard-previous-row) :type 'user-error)))

(ert-deftest t3-shell-dashboard-editor-header-shows-a-percent ()
  (let ((env (t3-shell-env--make :url "https://one.invalid" :name "50%d" :id "one" :state 'connected)))
    (save-window-excursion
      (let ((editor (t3-shell-dashboard-edit env "100%s done" "{}" "thing-save" nil)))
        (unwind-protect
            (with-current-buffer editor
              (should (string-search "100%%s done · 50%%d" header-line-format)))
          (with-current-buffer editor (set-buffer-modified-p nil))
          (kill-buffer editor))))))

;; Evil's keys come from `emulation-mode-map-alists', before the maps of the mode.
(ert-deftest t3-shell-dashboard-a-button-at-point-wins-over-the-key-of-its-row ()
  (dolist (mode '(t3-shell-usage-mode t3-shell-settings-mode t3-shell-scheduled-mode t3-shell-deliveries-mode t3-shell-mcp-mode t3-shell-access-mode))
    (with-temp-buffer
      (funcall mode)
      (let ((inhibit-read-only t)) (insert "Row  " (t3-shell-ui-button "Press" #'ignore) "\n"))
      (dolist (emulation-mode-map-alists (list nil (list (list (cons t (define-keymap "RET" #'forward-line))))))
        (goto-char (point-min))
        (should-not (eq 't3-shell-ui-press (key-binding (kbd "RET"))))
        (search-forward "[ Pr")
        (should (eq 't3-shell-ui-press (key-binding (kbd "RET"))))))))

;;; t3-shell-dashboard-unit.el ends here
