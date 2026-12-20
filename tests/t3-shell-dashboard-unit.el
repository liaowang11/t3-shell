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
    (should (equal "Invalid JSON. Correct it before saving"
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

;;; t3-shell-dashboard-unit.el ends here
