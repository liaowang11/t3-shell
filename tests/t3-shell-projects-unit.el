;;; t3-shell-projects-unit.el --- Unit tests for the T3 Shell project index -*- lexical-binding: t; -*-
;; emacs -Q --batch -L . -l tests/t3-shell-projects-unit.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 't3-shell-projects)

(setq t3-shell-sidebar--redraw-interval 0) ; no timer runs between the steps of a test

(defmacro t3-shell-projects-unit--with (projects rows &rest body)
  "BODY in an index buffer over two servers: PROJECTS as (URL . PROJECT), ROWS as (URL . ROW)."
  (declare (indent 2))
  `(let* ((t3-shell--environments (make-hash-table :test #'equal))
          (t3-shell--rows (make-hash-table :test #'equal))
          (t3-shell--row-order (make-hash-table :test #'equal))
          (t3-shell--sessions nil)
          (t3-shell-rows-changed-hook nil)
          (t3-shell-project-order nil)
          (one (t3-shell-env--make :url "one" :name "one" :state 'connected))
          (two (t3-shell-env--make :url "two" :name "two" :state 'connected)))
     (puthash "one" one t3-shell--environments)
     (puthash "two" two t3-shell--environments)
     (dolist (env (list one two))
       (t3-shell--apply-rows env (mapcar #'cdr (seq-filter (lambda (r) (equal (car r) (t3-shell-env-url env))) ,rows))))
     (with-temp-buffer
       (t3-shell-projects-mode)
       (setq t3-shell-projects--data
             (mapcar (lambda (p) (cons (t3-shell-env-by-url (car p)) (cdr p))) ,projects))
       (cl-letf (((symbol-function 'customize-save-variable) (lambda (var value) (set var value))))
         ,@body))))

(defun t3-shell-projects-unit--project (id title root key &rest fields)
  `(,@(cl-loop for (k v) on fields by #'cddr collect (cons k v))
    (id . ,id) (title . ,title) (workspaceRoot . ,root) (groupKey . ,key) (physicalKey . ,(concat "phys:" id))))

(defun t3-shell-projects-unit--row (id project &rest fields)
  `(,@(cl-loop for (k v) on fields by #'cddr collect (cons k v))
    (id . ,id) (title . ,id) (projectId . ,project) (latestRunId . "r") (status . "completed") (shelf . "active")))

(defun t3-shell-projects-unit--cells (id)
  (cadr (assoc id tabulated-list-entries)))

(ert-deftest t3-shell-projects-group-checkouts-across-servers ()
  (t3-shell-projects-unit--with
      (list (cons "one" (t3-shell-projects-unit--project "a" "spoon" "/w/a" "repo:spoon"))
            (cons "two" (t3-shell-projects-unit--project "b" "spoon" "/w/b" "repo:spoon"))
            (cons "one" (t3-shell-projects-unit--project "c" "other" "/w/c" "repo:other")))
      (list (cons "one" (t3-shell-projects-unit--row "t1" "a" 'projectActivity 1))
            (cons "two" (t3-shell-projects-unit--row "t2" "b" 'projectActivity 2))
            (cons "one" (t3-shell-projects-unit--row "t3" "c")))
    (t3-shell-projects--render)
    (let ((spoon (t3-shell-projects-unit--cells '(group "repo:spoon")))
          (other (t3-shell-projects-unit--cells '(group "repo:other"))))
      ;; One row for the repository, two checkouts on two servers, its strongest activity.
      (should (equal "2" (aref spoon 1)))
      (should (equal "2 checkouts" (aref spoon 4)))
      (should (equal "Unread" (substring-no-properties (aref spoon 2))))
      (should (equal "one, two" (aref spoon 3)))
      (should (equal "" (substring-no-properties (aref other 2)))))
    ;; The checkouts view lists each checkout with its own activity.
    (t3-shell-projects-toggle-checkouts)
    (should (equal "Working" (substring-no-properties (aref (t3-shell-projects-unit--cells '(checkout "one" "a")) 2))))
    (should (equal "Unread" (substring-no-properties (aref (t3-shell-projects-unit--cells '(checkout "two" "b")) 2))))
    ;; RET scope: the group's checkouts on both servers.
    (t3-shell-projects-toggle-checkouts)
    (goto-char (point-min))
    (while (not (equal '(group "repo:spoon") (tabulated-list-get-id))) (forward-line 1))
    (should (equal '(("one" . "a") ("two" . "b")) (t3-shell-projects--scope (t3-shell-projects--members))))))

;; An 84-column window must not hide what a project is doing.
(ert-deftest t3-shell-projects-puts-the-long-folder-last ()
  (with-temp-buffer
    (t3-shell-projects-mode)
    (let ((columns (append tabulated-list-format nil)))
      (should (equal '("Project" "Threads" "Activity" "Server" "Checkouts") (mapcar #'car columns)))
      (should (< (+ tabulated-list-padding (apply #'+ (mapcar (lambda (c) (1+ (cadr c))) (butlast columns)))) 76)))))

(ert-deftest t3-shell-projects-counts-families-and-unloaded-threads-in-each-checkout ()
  (t3-shell-projects-unit--with (t3-shell-projects-unit--spoon)
      (list (cons "one" (t3-shell-projects-unit--row "p" "a" 'projectActivity 2))
            (cons "one" (t3-shell-projects-unit--row "s" "a" 'lineage '((sideChat . t) (parentThreadId . "p"))))
            (cons "one" (t3-shell-projects-unit--row "x" "a" 'shelf "archive"))
            (cons "two" (t3-shell-projects-unit--row "p" "b" 'shelf "settled")))
    (let ((t3-shell--older-settled (make-hash-table :test #'eq)))
      (puthash one '((counts . (((projectId . "a") (count . 7)) ((projectId . "c") (count . 9))))) t3-shell--older-settled)
      (puthash two '((counts . (((projectId . "b") (count . 4))))) t3-shell--older-settled)
      (t3-shell-projects--render)
      (let ((cells (t3-shell-projects-unit--cells '(group "repo:spoon"))))
        (should (equal "13" (aref cells 1)))
        (should (equal "Unread" (substring-no-properties (aref cells 2)))))
      (should (equal "9" (aref (t3-shell-projects-unit--cells '(group "repo:other")) 1)))
      (t3-shell-projects-toggle-checkouts)
      (should (equal "8" (aref (t3-shell-projects-unit--cells '(checkout "one" "a")) 1)))
      (should (equal "5" (aref (t3-shell-projects-unit--cells '(checkout "two" "b")) 1))))))

(ert-deftest t3-shell-projects-manual-order-and-filter ()
  (t3-shell-projects-unit--with
      (list (cons "one" (t3-shell-projects-unit--project "a" "Alpha" "/w/a" "k:a"))
            (cons "one" (t3-shell-projects-unit--project "b" "Beta" "/w/b" "k:b"))
            (cons "one" (t3-shell-projects-unit--project "s" "scratch" "/w/s" "k:s" 'scratch t)))
      nil
    (t3-shell-projects--render)
    (should (equal '((group "k:a") (group "k:b") (group "scratch:one")) (mapcar #'car tabulated-list-entries)))
    ;; Stock names the scratch project "No project".
    (should (equal "No project" (aref (t3-shell-projects-unit--cells '(group "scratch:one")) 0)))
    (goto-char (point-min))
    (t3-shell-projects-move-down)
    ;; Moved, saved, and point stays on the moved row.
    (should (equal '("k:b" "k:a" "scratch:one") t3-shell-project-order))
    (should (equal '((group "k:b") (group "k:a") (group "scratch:one")) (mapcar #'car tabulated-list-entries)))
    (should (equal '(group "k:a") (tabulated-list-get-id)))
    (t3-shell-projects-filter "alpha")
    (should (equal '((group "k:a")) (mapcar #'car tabulated-list-entries)))
    (t3-shell-projects-filter "")
    (should (= 3 (length tabulated-list-entries)))))

(ert-deftest t3-shell-projects-archived-hidden-until-asked ()
  (t3-shell-projects-unit--with
      (list (cons "one" (t3-shell-projects-unit--project "a" "Alpha" "/w/a" "k:a"))
            (cons "one" (t3-shell-projects-unit--project "z" "Zed" "/w/z" "k:z" 'archived t)))
      nil
    (t3-shell-projects--render)
    (should (equal '((group "k:a")) (mapcar #'car tabulated-list-entries)))
    (t3-shell-projects-toggle-archived)
    (should (string-search "(archived)" (aref (t3-shell-projects-unit--cells '(group "k:z")) 0)))))

;; T3 marks a pinned project with pinnedAt; pinned groups sort before the others.
(ert-deftest t3-shell-projects-pinned-from-pinned-at ()
  (t3-shell-projects-unit--with
      (list (cons "one" (t3-shell-projects-unit--project "a" "Alpha" "/w/a" "k:a"))
            (cons "one" (t3-shell-projects-unit--project "z" "Zed" "/w/z" "k:z" 'pinnedAt "2026-11-24T00:00:00Z")))
      nil
    (t3-shell-projects--render)
    (should (equal '((group "k:z") (group "k:a")) (mapcar #'car tabulated-list-entries)))
    (should (string-search "⚲" (aref (t3-shell-projects-unit--cells '(group "k:z")) 0)))))

;; A stub for `t3-shell-request': records (URL METHOD PARAMS) in `calls' and answers from
;; ANSWER, a function of (URL METHOD PARAMS) returning (RESULT . FAILURE).
(defmacro t3-shell-projects-unit--requests (answer &rest body)
  (declare (indent 1))
  `(let ((calls nil))
     (cl-letf (((symbol-function 't3-shell-request)
                (lambda (env method params &optional callback _timeout)
                  (let ((reply (funcall ,answer (t3-shell-env-url env) method params)))
                    (setq calls (append calls (list (list (t3-shell-env-url env) method params))))
                    (when callback (funcall callback (car reply) (cdr reply)))))))
       ,@body)))

(defun t3-shell-projects-unit--goto (id)
  (goto-char (point-min))
  (while (and (not (eobp)) (not (equal id (tabulated-list-get-id)))) (forward-line 1))
  (should (equal id (tabulated-list-get-id))))

(defun t3-shell-projects-unit--spoon ()
  (list (cons "one" (t3-shell-projects-unit--project "a" "first" "/w/a" "repo:spoon"))
        (cons "two" (t3-shell-projects-unit--project "b" "second" "/w/b" "repo:spoon"))
        (cons "one" (t3-shell-projects-unit--project "c" "other" "/w/c" "repo:other"))))

;; A group change asks every server first; one refusal changes no checkout anywhere.
(ert-deftest t3-shell-projects-group-update-preflights-every-server-first ()
  (t3-shell-projects-unit--with (t3-shell-projects-unit--spoon) nil
    (t3-shell-projects--render)
    (t3-shell-projects-unit--goto '(group "repo:spoon"))
    (t3-shell-projects-unit--requests
        (lambda (url method _params)
          (if (and (equal url "two") (equal method "project-group-preflight"))
              (cons nil "The T3 session does not permit project changes.")
            (cons nil nil)))
      (cl-letf (((symbol-function 't3-shell-projects--fetch) #'ignore))
        (t3-shell-projects-toggle-pin))
      (should (seq-find (lambda (c) (equal "project-group-preflight" (cadr c))) calls))
      (should-not (seq-find (lambda (c) (equal "project-update" (cadr c))) calls))
      (should (string-match-p "does not permit project changes.*no checkout"
                              (with-current-buffer "*Messages*" (buffer-substring (line-beginning-position 0) (point-max))))))
    ;; With every server willing, both checkouts change, after both preflights.
    (t3-shell-projects-unit--requests (lambda (&rest _) (cons nil nil))
      (cl-letf (((symbol-function 't3-shell-projects--fetch) #'ignore))
        (t3-shell-projects-toggle-pin))
      (should (equal '("project-group-preflight" "project-group-preflight" "project-update" "project-update")
                     (mapcar #'cadr calls))))))

;; What was asked about is what may go: a checkout that joined or left meanwhile stops it.
(ert-deftest t3-shell-projects-remove-stops-when-the-group-changed ()
  (dolist (change '(nil joined left))
    (t3-shell-projects-unit--with (t3-shell-projects-unit--spoon) nil
      (t3-shell-projects--render)
      (t3-shell-projects-unit--goto '(group "repo:spoon"))
      (t3-shell-projects-unit--requests (lambda (&rest _) (cons nil nil))
        (cl-letf (((symbol-function 't3-shell-projects--fetch) #'ignore)
                  ((symbol-function 'yes-or-no-p)
                   (lambda (prompt)
                     (should (string-search "(2 checkouts)" prompt))
                     (pcase change
                       ('joined (push (cons one (t3-shell-projects-unit--project "d" "third" "/w/d" "repo:spoon"))
                                      t3-shell-projects--data))
                       ('left (setq t3-shell-projects--data
                                    (seq-remove (lambda (e) (equal "b" (alist-get 'id (cdr e)))) t3-shell-projects--data))))
                     (t3-shell-projects--render)
                     t)))
          (if (not change) (t3-shell-projects-remove)
            (should (string-search "Nothing was removed"
                                   (cadr (should-error (t3-shell-projects-remove) :type 'user-error))))))
        (should (equal (unless change 2)
                       (let ((n (seq-count (lambda (c) (equal "project-remove" (cadr c))) calls))) (and (> n 0) n))))))))

;; The filter also matches a member checkout's name and keeps the group row.
(ert-deftest t3-shell-projects-filter-by-member-checkout ()
  (t3-shell-projects-unit--with (t3-shell-projects-unit--spoon) nil
    (t3-shell-projects--render)
    (t3-shell-projects-filter "name:second")
    (should (equal '((group "repo:spoon")) (mapcar #'car tabulated-list-entries)))
    (t3-shell-projects-toggle-checkouts)
    (should (equal '((checkout "two" "b")) (mapcar #'car tabulated-list-entries)))))

;; The shared editor shows the overrides every checkout has in common, and saves only after
;; every server's preflight passed.
(ert-deftest t3-shell-projects-shared-settings-editor ()
  (t3-shell-projects-unit--with (t3-shell-projects-unit--spoon) nil
    (t3-shell-projects--render)
    (t3-shell-projects-unit--goto '(group "repo:spoon"))
    (let ((baselines '(("one" . "{\"a\":1,\"b\":2}") ("two" . "{\"a\":1,\"b\":3}")))
          (index (current-buffer))
          editor)
      (t3-shell-projects-unit--requests
          (lambda (url method _params)
            (pcase method
              ("project-settings" (cons `((baseline . ,(cdr (assoc url baselines))) (revision . ,(concat "rev-" url))) nil))
              ("projects" (cons (vconcat (mapcar #'cdr (seq-filter (lambda (p) (equal url (car p))) (t3-shell-projects-unit--spoon)))) nil))
              ("project-settings-preflight"
               (cons nil (and (equal url "two") "Project settings changed on the server. Reopen the editor before saving.")))
              (_ (cons nil nil))))
        (t3-shell-projects-settings (lambda (buffer) (setq editor buffer)))
        (unwind-protect
            (with-current-buffer editor
              (should (string-prefix-p "2 linked checkouts" header-line-format))
              (should (equal '((a . 1)) (json-parse-string (buffer-string) :object-type 'alist)))
              ;; Each server gets its own checkouts and the revision it gave.
              (should (equal '(("one" ["a"]) ("two" ["b"]))
                             (mapcar (lambda (c) (list (car c) (alist-get 'projectIds (nth 2 c))))
                                     (seq-filter (lambda (c) (equal "project-settings" (cadr c))) calls))))
              (erase-buffer)
              (insert "{\"a\":1,\"c\":true}")
              (setq calls nil)
              (let (failure)
                (t3-shell-projects-settings-save (lambda (_result problem) (setq failure problem)))
                (should (string-match-p "settings changed" failure)))
              (should (seq-find (lambda (c) (equal "project-settings-preflight" (cadr c))) calls))
              (should-not (seq-find (lambda (c) (equal "project-settings-save" (cadr c))) calls))
              (should (equal "rev-one" (alist-get 'revision (nth 2 (seq-find (lambda (c) (equal "project-settings-preflight" (cadr c))) calls))))))
          (kill-buffer editor))
        (should (buffer-live-p index))))))

;; w copies the checkout's directory.
(ert-deftest t3-shell-projects-copy-path ()
  (t3-shell-projects-unit--with (t3-shell-projects-unit--spoon) nil
    (t3-shell-projects--render)
    (t3-shell-projects-unit--goto '(group "repo:other"))
    (let ((kill-ring nil) (interprogram-cut-function nil))
      (t3-shell-projects-copy-path)
      (should (equal "/w/c" (current-kill 0 t))))))

;; C-u RET lists the threads of several chosen groups together.
(ert-deftest t3-shell-projects-open-several-groups ()
  (t3-shell-projects-unit--with (t3-shell-projects-unit--spoon) nil
    (t3-shell-projects--render)
    (let (scope)
      (cl-letf (((symbol-function 'completing-read-multiple)
                 (lambda (_prompt choices &rest _) (mapcar #'car choices)))
                ((symbol-function 't3-shell-sidebar-scoped) (lambda (_label s) (setq scope s) (current-buffer)))
                ((symbol-function 'switch-to-buffer) #'ignore))
        (t3-shell-projects-open '(4)))
      (should (equal '(("one" . "a") ("two" . "b") ("one" . "c")) scope)))))

;; The clone list shows each server's clones from T3's progress frames.
(ert-deftest t3-shell-projects-clone-list-renders-progress ()
  (t3-shell-projects-unit--with nil nil
    (let ((one (t3-shell-env-by-url "one")))
      (unwind-protect
          (let ((t3-shell-projects--clones (make-hash-table :test #'equal)))
            (t3-shell-projects--clones-buffer)
            (t3-shell-projects--clone-event one '((event . "project-clones")
                                                  (clones . [((projectId . "p1") (destinationPath . "/w/clone") (phase . "running")
                                                              (stage . "receiving") (percent . 40) (stalled . :false))])))
            (with-current-buffer (get-buffer t3-shell-projects--clones-buffer-name)
              (let ((cells (cadr (assoc '("one" "p1") tabulated-list-entries))))
                (should (equal ["/w/clone" "running" "receiving" "40%" "one"] cells)))
              ;; A finished clone is announced, as stock's "Cloned NAME" toast.
              (cl-letf (((symbol-function 't3-shell-refresh-rows) #'ignore))
                (t3-shell-projects--clone-event one '((event . "project-clones")
                                                      (clones . [((projectId . "p1") (destinationPath . "/w/clone") (phase . "done")
                                                                  (stage . "checkout") (percent . 100) (stalled . :false))]))))
              (should (string-match-p "Cloned clone (/w/clone)"
                                      (with-current-buffer "*Messages*" (buffer-substring (line-beginning-position 0) (point-max)))))))
        (when (get-buffer t3-shell-projects--clones-buffer-name) (kill-buffer t3-shell-projects--clones-buffer-name))))))

;; A group of several checkouts is named as stock names it: a title they all share (unless it
;; is just the repository's name), else the repository's display name.
(ert-deftest t3-shell-projects-group-label-like-stock ()
  (let ((identity '((canonicalKey . "github.com/octocat/spoon-knife") (name . "Spoon-Knife")
                    (origin . ((canonicalKey . "github.com/octocat/spoon-knife") (displayName . "octocat/Spoon-Knife"))))))
    (t3-shell-projects-unit--with
        (list (cons "one" (t3-shell-projects-unit--project "a" "group-first" "/w/a" "github.com/octocat/spoon-knife" 'repositoryIdentity identity))
              (cons "two" (t3-shell-projects-unit--project "b" "group-second" "/w/b" "github.com/octocat/spoon-knife" 'repositoryIdentity identity))
              (cons "one" (t3-shell-projects-unit--project "c" "Spoon group" "/w/c" "k:c" 'repositoryIdentity identity))
              (cons "two" (t3-shell-projects-unit--project "d" "Spoon group" "/w/d" "k:c" 'repositoryIdentity identity))
              (cons "one" (t3-shell-projects-unit--project "e" "Spoon-Knife" "/w/e" "k:e" 'repositoryIdentity identity))
              (cons "two" (t3-shell-projects-unit--project "f" "Spoon-Knife" "/w/f" "k:e" 'repositoryIdentity identity)))
        nil
      (t3-shell-projects--render)
      (should (equal "octocat/Spoon-Knife" (aref (t3-shell-projects-unit--cells '(group "github.com/octocat/spoon-knife")) 0)))
      (should (equal "Spoon group" (aref (t3-shell-projects-unit--cells '(group "k:c")) 0)))
      (should (equal "octocat/Spoon-Knife" (aref (t3-shell-projects-unit--cells '(group "k:e")) 0)))
      ;; A checkout row keeps its own title.
      (t3-shell-projects-toggle-checkouts)
      (should (equal "group-second" (aref (t3-shell-projects-unit--cells '(checkout "two" "b")) 0))))))

;; A hidden archived checkout of the group neither joins the editor nor blocks its save.
(ert-deftest t3-shell-projects-settings-ignore-hidden-archived-checkout ()
  (let ((projects (list (cons "one" (t3-shell-projects-unit--project "a" "first" "/w/a" "repo:spoon"))
                        (cons "two" (t3-shell-projects-unit--project "b" "second" "/w/b" "repo:spoon" 'archived t)))))
    (t3-shell-projects-unit--with projects nil
      (t3-shell-projects--render)
      (t3-shell-projects-unit--goto '(group "repo:spoon"))
      (let (editor failure done)
        (t3-shell-projects-unit--requests
            (lambda (url method _params)
              (pcase method
                ("project-settings" (cons '((baseline . "{}") (revision . "r")) nil))
                ("project-settings-save" (cons '((baseline . "{\"defaultAutoPull\":true}") (revision . "r2")) nil))
                ("projects" (cons (vconcat (mapcar #'cdr (seq-filter (lambda (p) (equal url (car p))) projects))) nil))
                (_ (cons nil nil))))
          (t3-shell-projects-settings (lambda (buffer) (setq editor buffer)))
          (unwind-protect
              (with-current-buffer editor
                (erase-buffer)
                (insert "{\"defaultAutoPull\":true}")
                (t3-shell-projects-settings-save (lambda (_r problem) (setq failure problem done t)))
                (should done)
                (should-not failure)
                (should (equal '("one") (mapcar #'car (seq-filter (lambda (c) (equal "project-settings-save" (cadr c))) calls)))))
            (kill-buffer editor)))))))

;; The list redraws while the question waits; the answer is for the clone it named.
(ert-deftest t3-shell-projects-clone-cancel-takes-the-clone-it-named ()
  (t3-shell-projects-unit--with nil nil
    (let ((t3-shell-projects--clones (make-hash-table :test #'equal)) sent named)
      (unwind-protect
          (progn
            (puthash "one" '(((projectId . "p1") (destinationPath . "/w/first") (phase . "running"))
                             ((projectId . "p2") (destinationPath . "/w/second") (phase . "running")))
                     t3-shell-projects--clones)
            (with-current-buffer (t3-shell-projects--clones-buffer)
              (goto-char (point-min))
              (setq named (cadr (tabulated-list-get-id)))
              (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) (forward-line 1) t))
                        ((symbol-function 't3-shell-request) (lambda (_env method params &rest _) (push (cons method params) sent))))
                (t3-shell-projects-clone-cancel))
              (should-not (equal named (cadr (tabulated-list-get-id))))
              (should (equal `(("clone-cancel" (projectId . ,named))) sent))))
        (when (get-buffer t3-shell-projects--clones-buffer-name) (kill-buffer t3-shell-projects--clones-buffer-name))))))

(ert-deftest t3-shell-projects-move-keeps-what-is-not-shown ()
  (t3-shell-projects-unit--with
      (list (cons "one" (t3-shell-projects-unit--project "a" "Alpha app" "/w/a" "k:a"))
            (cons "one" (t3-shell-projects-unit--project "b" "Beta" "/w/b" "k:b"))
            (cons "one" (t3-shell-projects-unit--project "c" "Gamma app" "/w/c" "k:c")))
      nil
    ;; k:x and k:y are on a server that is not connected.
    (setq t3-shell-project-order '("k:x" "k:a" "k:y" "k:b" "k:c"))
    (t3-shell-projects-filter "app")
    (should (equal '((group "k:a") (group "k:c")) (mapcar #'car tabulated-list-entries)))
    (goto-char (point-min))
    (t3-shell-projects-move-down)
    ;; One step passes the next group shown, not the one the filter hides.
    (should (equal '((group "k:c") (group "k:a")) (mapcar #'car tabulated-list-entries)))
    (should (equal '("k:x" "k:y" "k:b" "k:c" "k:a") t3-shell-project-order))
    (should-error (t3-shell-projects-move-down) :type 'user-error)
    (t3-shell-projects-move-up)
    (should (equal '((group "k:a") (group "k:c")) (mapcar #'car tabulated-list-entries)))
    (should (equal '("k:x" "k:y" "k:b" "k:a" "k:c") t3-shell-project-order))))

(ert-deftest t3-shell-projects-checkout-choices-are-distinct ()
  (t3-shell-projects-unit--with
      (list (cons "one" (t3-shell-projects-unit--project "a" "app" "/w/a" "k:a"))
            (cons "two" (t3-shell-projects-unit--project "b" "app" "/w/a" "k:a")))
      nil
    (setf (t3-shell-env-name two) "one")
    (dolist (n '(0 1))
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt choices &rest _) (car (nth n choices)))))
        (should (eq (nth n t3-shell-projects--data) (t3-shell-projects--read-checkout t3-shell-projects--data)))))))

(ert-deftest t3-shell-projects-toggle-checkouts-stays-on-the-project ()
  (t3-shell-projects-unit--with
      (list (cons "one" (t3-shell-projects-unit--project "a" "Alpha" "/w/a" "k:a"))
            (cons "two" (t3-shell-projects-unit--project "a2" "Alpha" "/w/a2" "k:a"))
            (cons "one" (t3-shell-projects-unit--project "b" "Beta" "/w/b" "k:b"))
            (cons "one" (t3-shell-projects-unit--project "c" "Gamma" "/w/c" "k:c")))
      nil
    (t3-shell-projects--render)
    (goto-char (point-min))
    (forward-line 1)
    (should (equal '(group "k:b") (tabulated-list-get-id)))
    (t3-shell-projects-toggle-checkouts)
    (should (equal '(checkout "one" "b") (tabulated-list-get-id)))
    (t3-shell-projects-toggle-checkouts)
    (should (equal '(group "k:b") (tabulated-list-get-id)))))

(provide 't3-shell-projects-unit)

;; H offers the hosts stock's Add-project palette treats as ready: available and not
;; unauthenticated (buildAddProjectRemoteSourceReadiness); the lookup's remote is cloned.
(ert-deftest t3-shell-projects-clone-hosted-offers-ready-hosts ()
  (t3-shell-projects-unit--with nil nil
    (let ((one (t3-shell-env-by-url "one")) offered calls cloned)
      (cl-letf (((symbol-function 't3-shell-request-sync)
                 (lambda (_env method params &rest _)
                   (push (list method params) calls)
                   (pcase method
                     ("clone-hosts" [((kind . "github") (label . "GitHub") (status . "available") (auth . "authenticated"))
                                     ((kind . "bitbucket") (label . "Bitbucket") (status . "available") (auth . "unauthenticated"))
                                     ((kind . "gitlab") (label . "GitLab") (status . "missing") (auth . "unknown"))
                                     ((kind . "forgejo") (label . "Forgejo") (status . "available") (auth . "unknown"))])
                     ("clone-lookup" '((name . "o/r") (remote . "https://example.invalid/o/r.git"))))))
                ((symbol-function 'completing-read)
                 (lambda (_prompt choices &rest _) (setq offered (mapcar #'car choices)) (car offered)))
                ((symbol-function 'read-string)
                 (lambda (prompt &rest _) (if (string-prefix-p "Repository" prompt) "o/r" (if (string-prefix-p "New" prompt) "/w/r" "R"))))
                ((symbol-function 't3-shell-projects-clone) (lambda (&rest args) (setq cloned args))))
        (t3-shell-projects-clone-hosted one))
      (should (equal '("GitHub (github, authenticated)" "Forgejo (forgejo, unknown)") offered))
      (should (equal '((provider . "github") (repository . "o/r")) (cadr (assoc "clone-lookup" calls))))
      (should (equal (list one "https://example.invalid/o/r.git" "/w/r" "R") cloned)))))

(ert-deftest t3-shell-projects-add-does-not-expand-remote-paths-locally ()
  (let ((remote (t3-shell-env--make :url "https://devbox.example.com:3773" :name "devbox" :state 'connected))
        (local (t3-shell-env--make :url "http://127.0.0.1:3773" :name "local" :state 'connected)))
    (should (t3-shell-projects--local-env-p local))
    (should-not (t3-shell-projects--local-env-p remote))))

(ert-deftest t3-shell-projects-first-uses-cache-when-default-grouping ()
  (let ((t3-shell--projects (make-hash-table :test #'equal))
        (t3-shell--projects-loaded (make-hash-table :test #'equal))
        (t3-shell-project-order '("k2"))
        (t3-shell-project-grouping-mode "repository")
        (t3-shell-project-grouping-overrides nil)
        (env (t3-shell-env--make :url "one" :state 'connected))
        (sync-calls 0))
    (puthash "one" (list (t3-shell-projects-unit--project "p1" "One" "/w/1" "k1")
                         (t3-shell-projects-unit--project "p2" "Two" "/w/2" "k2"))
             t3-shell--projects)
    (puthash "one" t t3-shell--projects-loaded)
    (cl-letf (((symbol-function 't3-shell-request-sync)
               (lambda (&rest _) (cl-incf sync-calls) nil)))
      (let ((picked (t3-shell-projects-first env)))
        (should (equal "p2" (alist-get 'id picked)))
        (should (zerop sync-calls))))))

(ert-deftest t3-shell-projects-on-rows-changed-skips-fetch-when-projects-unchanged ()
  (t3-shell-projects-unit--with nil nil
    (let ((buf (get-buffer-create t3-shell-projects--buffer-name))
          (t3-shell--projects (make-hash-table :test #'equal))
          (fetch-rpcs 0))
      (puthash "one" (list (t3-shell-projects-unit--project "p1" "Alpha" "/w/a" "k1")) t3-shell--projects)
      (puthash "two" nil t3-shell--projects)
      (unwind-protect
          (cl-letf (((symbol-function 't3-shell-request)
                     (lambda (env method _params &optional cb _t)
                       (when (equal method "projects")
                         (cl-incf fetch-rpcs)
                         (when cb (funcall cb (gethash (t3-shell-env-url env) t3-shell--projects) nil))))))
            (with-current-buffer buf
              (t3-shell-projects-mode)
              (t3-shell-projects--fetch))
            (should (= 2 fetch-rpcs))
            (set-window-buffer (selected-window) buf) ; a hidden index waits until it is shown
            ;; Unchanged projects -> re-renders without issuing any "projects" RPC.
            (t3-shell-projects--on-rows-changed)
            (should (= 2 fetch-rpcs))
            ;; Changed projects -> refetch only the server whose project list changed.
            (puthash "one" (list (t3-shell-projects-unit--project "p1" "Alpha" "/w/a" "k1")
                                 (t3-shell-projects-unit--project "p2" "Beta" "/w/b" "k2"))
                     t3-shell--projects)
            (t3-shell-projects--on-rows-changed)
            (should (= 3 fetch-rpcs)))
        (when (buffer-live-p buf) (kill-buffer buf))))))

(ert-deftest t3-shell-projects-first-ready-slow-host-and-late-reply ()
  (let* ((a (t3-shell-env--make :url "https://mac.example" :name "Mac" :state 'connected))
         (b (t3-shell-env--make :url "https://pn.example" :name "PN50" :state 'connected))
         (t3-shell--environments (make-hash-table :test #'equal))
         (t3-shell--projects (make-hash-table :test #'equal))
         (t3-shell-rows-changed-hook nil) (t3-shell-client-state-functions nil)
         (t3-shell-projects--buffer-name "*T3 progressive projects*")
         (t3-shell-servers nil) callbacks index viewed)
    (dolist (env (list a b)) (puthash (t3-shell-env-url env) env t3-shell--environments))
    (cl-labels ((reply (env title error)
                  (funcall (cdr (assq env callbacks))
                           (and title (list (t3-shell-projects-unit--project title title "/work" "repo"))) error)))
      (unwind-protect
          (save-window-excursion
            (cl-letf (((symbol-function 't3-shell-request)
                       (lambda (env method _params &optional cb _timeout)
                         (should (equal method "projects")) (push (cons env cb) callbacks)))
                      ((symbol-function 't3-shell-sidebar-scoped)
                       (lambda (_label scope) (setq viewed scope) (current-buffer))))
              (setq index (t3-shell-projects-index))
              (with-current-buffer index
                (let ((old (cdr (assq b callbacks))))
                  (reply a "Alpha" nil)
                  (should (string-search "Loading" (buffer-string)))
                  (goto-char (point-min)) (search-forward "Alpha")
                  (call-interactively (key-binding (kbd "RET")))
                  (should (equal viewed '(("https://mac.example" . "Alpha"))))
                  (should-error (t3-shell-projects-toggle-pin) :type 'user-error)
                  (reply b nil "Could not load projects")
                  (should (string-search "Error" (buffer-string)))
                  (should (string-search "Could not load projects" (buffer-string)))
                  (should (string-search "Alpha" (buffer-string)))
                  (should-error (t3-shell-projects-toggle-pin) :type 'user-error)
                  (goto-char (point-min)) (search-forward "PN50")
                  (cl-letf (((symbol-function 'completing-read)
                             (lambda (_prompt choices &rest _)
                               (should (member "Retry projects" choices)) "Retry projects")))
                    (call-interactively (key-binding (kbd "RET"))))
                  (should (= (length callbacks) 3))
                  (should (eq (caar callbacks) b))
                  (should (string-search "Alpha" (buffer-string)))
                  (call-interactively (key-binding (kbd "g")))
                  (funcall old (list (t3-shell-projects-unit--project "id" "Stale" "/w" "repo")) nil)
                  (should-not (string-search "Stale" (buffer-string)))
                  (reply b "Beta" nil) (reply a "Alpha" nil)
                  (should (equal (mapcar (lambda (e) (alist-get 'id (cdr e))) t3-shell-projects--data)
                                 '("Alpha" "Beta")))
                  (should-not t3-shell-projects--loading)
                  (should-not (string-search "Error" (buffer-string)))
                  ;; While known lists reload, no row comes and goes; the mode line says it.
                  (call-interactively (key-binding (kbd "g")))
                  (should t3-shell-projects--loading)
                  (should-not (string-search "Loading" (buffer-string)))
                  (reply b "Beta" nil) (reply a "Alpha" nil)
                  (setf (t3-shell-env-state b) 'connecting)
                  (run-hook-with-args 't3-shell-client-state-functions b)
                  (goto-char (point-min)) (search-forward "Alpha")
                  (should-error (t3-shell-projects-settings) :type 'user-error)
                  (should-error (t3-shell-projects-toggle-pin) :type 'user-error)
                  (should (string-search "Loading" (buffer-string)))
                  (setf (t3-shell-env-state b) 'disconnected)
                  (run-hook-with-args 't3-shell-client-state-functions b)
                  (should (string-search "Offline" (buffer-string)))
                  (should (string-search "Alpha" (buffer-string)))))))
        (when (buffer-live-p index) (kill-buffer index))))))

;;;; Keys, context and guards

(ert-deftest t3-shell-projects-keys-follow-emacs-conventions ()
  (let ((map t3-shell-projects-mode-map))
    (pcase-dolist (`(,key . ,command)
                   '(("c" . t3-shell-projects-new-thread) ("r" . t3-shell-projects-rename)
                     ("D" . t3-shell-projects-remove) ("f" . t3-shell-projects-filter)
                     ("/" . t3-shell-projects-filter) ("C-c ." . t3-shell-actions)
                     ;; n and p move by line, as in any tabulated list.
                     ("n" . next-line) ("p" . previous-line)))
      (should (equal (cons key command) (cons key (lookup-key map (kbd key)))))))
  ;; The clone list refreshes through `revert-buffer', like any tabulated list.
  (should (eq 'revert-buffer (lookup-key t3-shell-projects-clones-mode-map (kbd "g"))))
  (should (eq 't3-shell-projects-settings-cancel (lookup-key t3-shell-projects-settings-mode-map (kbd "C-c C-k")))))

(ert-deftest t3-shell-projects-context-server-is-the-row-at-point ()
  (t3-shell-projects-unit--with (t3-shell-projects-unit--spoon) nil
    (t3-shell-projects--render)
    (let ((one (t3-shell-env-by-url "one")))
      ;; A group on one server is that server's; a group across servers names none.
      (t3-shell-projects-unit--goto '(group "repo:other"))
      (should (eq one (t3-shell-context-environment)))
      (t3-shell-projects-unit--goto '(group "repo:spoon"))
      (should-not (t3-shell-context-environment))
      (t3-shell-projects-toggle-checkouts)
      (t3-shell-projects-unit--goto '(checkout "two" "b"))
      (should (eq (t3-shell-env-by-url "two") (t3-shell-context-environment)))
      (goto-char (point-max))
      (should-not (t3-shell-context-environment)))))

(ert-deftest t3-shell-projects-commands-read-the-server-of-the-row ()
  (t3-shell-projects-unit--with (t3-shell-projects-unit--spoon) nil
    (t3-shell-projects--render)
    (t3-shell-projects-toggle-checkouts)
    (t3-shell-projects-unit--goto '(checkout "two" "b"))
    (let ((two (t3-shell-env-by-url "two")) created defaults)
      (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Fresh"))
                ((symbol-function 't3-shell-request)
                 (lambda (env method params &rest _) (push (list env method params) created))))
        (cl-letf (((symbol-function 'completing-read) (lambda (&rest args) (ert-fail (list 'asked args)))))
          (call-interactively #'t3-shell-projects-create))
        (should (equal (list two "project-create" '((title . "Fresh"))) (pop created)))
        ;; With a prefix argument, choose; the row's server is the default.
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt choices _pred _req _init _hist default)
                     (push default defaults)
                     (car (rassq (t3-shell-env-by-url "one") choices)))))
          (let ((current-prefix-arg '(4))) (call-interactively #'t3-shell-projects-create)))
        (should (string-prefix-p "two" (car defaults)))
        (should (eq (t3-shell-env-by-url "one") (car (pop created))))))))

(defconst t3-shell-projects-unit--anywhere
  '(t3-shell-projects-index t3-shell-projects-add t3-shell-projects-create t3-shell-projects-browse
    t3-shell-projects-clone t3-shell-projects-clone-hosted t3-shell-projects-clones
    t3-shell-projects-import-sessions)
  "Project commands meant to run from any buffer.")

(ert-deftest t3-shell-projects-commands-refuse-other-buffers-before-asking ()
  (dolist (spec `((,t3-shell-projects-mode-map t3-shell-projects-mode)
                  (,t3-shell-projects-clones-mode-map t3-shell-projects-clones-mode)
                  (,t3-shell-projects-settings-mode-map t3-shell-projects-settings-mode)))
    (pcase-let ((`(,map ,mode) spec)
                (commands nil))
      (cl-labels ((walk (keymap)
                    (map-keymap (lambda (_event binding)
                                  (cond ((keymapp binding) (walk binding))
                                        ((and (symbolp binding) (commandp binding)
                                              (string-prefix-p "t3-shell-projects-" (symbol-name binding))
                                              (not (memq binding t3-shell-projects-unit--anywhere)))
                                         (push binding commands))))
                                keymap)))
        (walk map))
      (should commands)
      (dolist (command commands)
        (should (equal (list command mode) (list command (car (memq mode (command-modes command))))))
        (with-temp-buffer
          (cl-letf* ((fail (lambda (&rest args) (ert-fail (list 'prompted command args))))
                     ((symbol-function 'read-string) fail) ((symbol-function 'completing-read) fail)
                     ((symbol-function 'completing-read-multiple) fail)
                     ((symbol-function 'yes-or-no-p) fail) ((symbol-function 'y-or-n-p) fail))
            (should (equal (list command 'user-error)
                           (list command (car (should-error (call-interactively command) :type 'user-error)))))))))))

(ert-deftest t3-shell-projects-clone-cancel-names-the-destination ()
  (t3-shell-projects-unit--with nil nil
    (let ((one (t3-shell-env-by-url "one")) asked sent)
      (unwind-protect
          (let ((t3-shell-projects--clones (make-hash-table :test #'equal)))
            (puthash "one" '(((projectId . "p1") (destinationPath . "/w/clone") (phase . "running"))) t3-shell-projects--clones)
            (with-current-buffer (t3-shell-projects--clones-buffer)
              (goto-char (point-min))
              (cl-letf (((symbol-function 'y-or-n-p) (lambda (prompt) (push prompt asked) nil))
                        ((symbol-function 'yes-or-no-p) (lambda (&rest _) (ert-fail "Asked with yes-or-no-p")))
                        ((symbol-function 't3-shell-request) (lambda (&rest args) (push args sent))))
                (t3-shell-projects-clone-cancel))
              (should (string-search "/w/clone" (car asked)))
              (should-not sent)
              ;; g asks the servers for the list again.
              (cl-letf (((symbol-function 't3-shell-connected-environments) (lambda () (list one)))
                        ((symbol-function 't3-shell-request) (lambda (_env method &rest _) (push method sent))))
                (revert-buffer))
              (should (equal '("clone-watch") sent))))
        (when (get-buffer t3-shell-projects--clones-buffer-name) (kill-buffer t3-shell-projects--clones-buffer-name))))))

(ert-deftest t3-shell-projects-settings-cancel-asks-only-when-changed ()
  (let (asked)
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (prompt) (push prompt asked) nil)))
      (let ((buffer (generate-new-buffer "*T3 Settings: unit*")))
        (with-current-buffer buffer
          (t3-shell-projects-settings-mode)
          (insert "{}")
          (call-interactively #'t3-shell-projects-settings-cancel))
        (should (buffer-live-p buffer))
        (should asked)
        (setq asked nil)
        (with-current-buffer buffer
          (set-buffer-modified-p nil)
          (call-interactively #'t3-shell-projects-settings-cancel))
        (should-not asked)
        (should-not (buffer-live-p buffer))))))

;;;; Redraws and filters

(ert-deftest t3-shell-projects-redraw-keeps-an-unselected-window-in-place ()
  (t3-shell-projects-unit--with
      (cl-loop for i below 60
               collect (cons "one" (t3-shell-projects-unit--project
                                    (format "p%d" i) (format "Project %02d" i) "/w" (format "k%d" i))))
      nil
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer (current-buffer))
      (t3-shell-projects--render)
      (let ((window (selected-window)) (list (current-buffer)))
        (goto-char (point-min))
        (search-forward "Project 30")
        (set-window-start window (save-excursion (forward-line -4) (point)) t)
        (set-window-point window (point))
        (let ((start (window-start window)) (point (point)))
          (select-window (split-window))
          (switch-to-buffer "*scratch*")
          (with-current-buffer list
            (goto-char (point-min))
            (t3-shell-projects--render))
          (should (= start (window-start window)))
          (should (= point (window-point window))))))))

(ert-deftest t3-shell-projects-rename-keeps-its-row ()
  "The project named in the prompt is renamed even when a refresh removes its row meanwhile."
  (t3-shell-projects-unit--with
      (list (cons "one" (t3-shell-projects-unit--project "p1" "alpha" "/a" "ka"))
            (cons "one" (t3-shell-projects-unit--project "p2" "beta" "/b" "kb")))
      nil
    (t3-shell-projects--render)
    (goto-char (point-min))
    (search-forward "beta")
    (let (renamed)
      (cl-letf (((symbol-function 'read-string)
                 (lambda (&rest _)
                   (setq t3-shell-projects--data (seq-take t3-shell-projects--data 1))
                   (t3-shell-projects--render)
                   "gamma"))
                ((symbol-function 't3-shell-projects--each)
                 (lambda (entries &rest _) (setq renamed (mapcar (lambda (e) (alist-get 'id (cdr e))) entries)))))
        (call-interactively #'t3-shell-projects-rename))
      (should (equal '("p2") renamed)))))

(ert-deftest t3-shell-projects-empty-choice-does-nothing ()
  "RET on an empty prompt, which default completion allows, is not an answer."
  (t3-shell-projects-unit--with
      (list (cons "one" (t3-shell-projects-unit--project "p1" "alpha" "/a" "k"))
            (cons "two" (t3-shell-projects-unit--project "p2" "alpha" "/b" "k")))
      nil
    (t3-shell-projects--render)
    (goto-char (point-min))
    (search-forward "alpha")
    (let ((env (caar t3-shell-projects--data)) sent)
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) ""))
                ((symbol-function 't3-shell-new) (lambda (&rest args) (push args sent)))
                ((symbol-function 't3-shell-request) (lambda (&rest args) (push args sent)))
                ((symbol-function 't3-shell-request-sync)
                 (lambda (_env method &rest _)
                   (pcase method
                     ("session-scan" '((candidates ((path . "/a") (threadCount . 1)))))
                     ("clone-hosts" '(((status . "available") (kind . "github") (label . "GitHub"))))
                     ("project-browse" '((parentPath . "/a/") (entries ((name . "b") (fullPath . "/a/b")))))))))
        (dolist (command (list #'t3-shell-projects-new-thread
                               (lambda () (t3-shell-projects-import-sessions env))
                               (lambda () (t3-shell-projects-clone-hosted env))
                               (lambda () (t3-shell-projects-browse env "/a"))))
          (should (equal (list command "Nothing chosen")
                         (list command (cadr (should-error (funcall command) :type 'user-error))))))
        (should-not sent)))))

(ert-deftest t3-shell-projects-filter-takes-the-sidebar-words ()
  "Filters are plain words here as in the sidebar; no text is an invalid filter."
  (t3-shell-projects-unit--with
      (list (cons "one" (t3-shell-projects-unit--project "a" "Alpha" "/w/first" "k:a" 'pinnedAt "2026-01-01T00:00:00Z"))
            (cons "two" (t3-shell-projects-unit--project "b" "Beta" "/w/second" "k:b")))
      nil
    (let ((ids (lambda (filter)
                 (t3-shell-projects-filter filter)
                 (delq nil (mapcar (lambda (row) (and (eq 'group (car-safe (car row))) (cadar row))) tabulated-list-entries)))))
      (should (equal '("k:a") (funcall ids "ALPHA")))
      (should (equal '("k:b") (funcall ids "p:bet")))
      (should (equal '("k:b") (funcall ids "/w/second")))
      (should (equal '("k:b") (funcall ids "two")))
      (should (equal '("k:a") (funcall ids "status:pinned")))
      (should (equal '() (funcall ids "alpha beta")))
      (should (equal '() (funcall ids "name:second")))
      ;; A project has no agent or last message.
      (should (equal '() (funcall ids "agent:codex")))
      (should (equal '() (funcall ids "a[")))
      (t3-shell-projects-filter "alpha")
      (cl-letf (((symbol-function 'read-string)
                 (lambda (_prompt &optional initial _history default &rest _)
                   (should (equal "alpha" initial))
                   (or default ""))))
        (call-interactively #'t3-shell-projects-filter))
      (should-not t3-shell-projects--filter))))

(ert-deftest t3-shell-projects-hidden-index-is-drawn-when-shown ()
  (t3-shell-projects-unit--with
      (list (cons "one" (t3-shell-projects-unit--project "p1" "alpha" "/a" "k"))) nil
    (save-window-excursion
      (set-window-buffer (selected-window) "*scratch*")
      (rename-buffer t3-shell-projects--buffer-name t)
      (let ((syncs 0))
        (cl-letf (((symbol-function 't3-shell-projects--sync) (lambda (&rest _) (cl-incf syncs))))
          (with-current-buffer t3-shell-projects--buffer-name
            (t3-shell-projects--on-rows-changed)
            (should (= 0 syncs))
            (set-window-buffer (selected-window) (current-buffer))
            (run-hook-with-args 'window-buffer-change-functions (selected-window))
            (should (= 1 syncs))
            (t3-shell-projects--on-rows-changed)
            (should (= 2 syncs))))))))

;; T3 announces every change, so the list often reloads while someone works on it.
(ert-deftest t3-shell-projects-group-commands-work-during-a-reload ()
  (t3-shell-projects-unit--with nil nil
    (let ((t3-shell--projects (make-hash-table :test #'equal)) (answering (list one)) (failure nil))
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (env _method _params &optional callback _timeout)
                   (when (memq env answering)
                     (let ((url (t3-shell-env-url env)))
                       (funcall callback (unless failure (list (t3-shell-projects-unit--project url url "/w" "k1")))
                                failure))))))
        (cl-flet ((check-group ()
                    (goto-char (point-min))
                    (while (not (equal '(group "k1") (tabulated-list-get-id))) (forward-line 1))
                    (t3-shell-projects--check-group-complete)
                    (length (t3-shell-projects--members))))
          ;; One server has never answered.
          (t3-shell-projects--fetch)
          (should-error (check-group) :type 'user-error)
          ;; Both have, and are asked again.
          (setq answering (list one two))
          (t3-shell-projects--fetch)
          (setq answering nil)
          (t3-shell-projects--fetch)
          (t3-shell-projects--fetch)
          (should t3-shell-projects--loading)
          (should (= 2 (check-group)))
          ;; A failed reload takes a server's projects away: unknown again, also while it is retried.
          (setq answering (list two) failure "No answer")
          (t3-shell-projects--fetch)
          (setq answering (list one) failure nil)
          (t3-shell-projects--fetch)
          (should-error (check-group) :type 'user-error))))))

(ert-deftest t3-shell-projects-reload-keeps-rows-until-the-reply ()
  (t3-shell-projects-unit--with nil nil
    (let ((t3-shell--projects (make-hash-table :test #'equal)) (answer t))
      (cl-letf (((symbol-function 't3-shell-request)
                 (lambda (_env _method _params &optional callback _timeout)
                   (when answer
                     (funcall callback (list (t3-shell-projects-unit--project "p1" "Alpha" "/w/a" "k1")) nil)))))
        (t3-shell-projects--fetch)
        (should (string-search "Alpha" (buffer-string)))
        (setq answer nil)
        (t3-shell-projects--fetch)
        (should (string-search "Alpha" (buffer-string)))
        (should t3-shell-projects--loading)))))

;;; t3-shell-projects-unit.el ends here
