;;; t3-shell-acp-unit.el --- Unit tests for ACP session import -*- lexical-binding: t; -*-
(require 'ert)
(require 't3-shell-acp)

(defconst t3-shell-acp-test--sessions
  '(((sessionId . "s-new") (cwd . "/w") (title . "New one") (updatedAt . "2026-11-20T10:00:00.000Z") (importedThreadId))
    ((sessionId . "s-done") (cwd . "/w") (title) (updatedAt) (importedThreadId . "thread-1"))
    ((sessionId . "s-pending") (cwd . "/w") (title . "Pending") (updatedAt)
     (importedThreadId . "thread-2") (nativeHistoryPending . t))))

(ert-deftest t3-shell-acp-usable-instances ()
  "Only enabled instances whose agent lists sessions are offered."
  (should (equal '("b")
                 (mapcar (lambda (i) (alist-get 'instanceId i))
                         (t3-shell-acp--usable-instances
                          '(((instanceId . "a") (enabled . :false) (nativeSessions (canList . t)))
                            ((instanceId . "b") (enabled . t) (nativeSessions (canList . t) (canLoad . t)))
                            ((instanceId . "c") (enabled . t) (nativeSessions (canList . :false)))
                            ((instanceId . "d") (enabled . t) (nativeSessions))))))))

(ert-deftest t3-shell-acp-needs-import ()
  "As stock: not imported yet, or imported with its history still pending."
  (should (equal '(t nil t) (mapcar (lambda (s) (and (t3-shell-acp--needs-import s) t)) t3-shell-acp-test--sessions))))

(ert-deftest t3-shell-acp-choices ()
  "Labels show the title (or the id) and the id; deletion offers only sessions never imported."
  (let ((choices (t3-shell-acp--choices t3-shell-acp-test--sessions)))
    (should (equal '("New one  s-new" "s-done  s-done" "Pending  s-pending") (mapcar #'car choices)))
    (should (equal "s-done" (alist-get 'sessionId (cdr (nth 1 choices))))))
  (should (equal '("New one  s-new") (mapcar #'car (t3-shell-acp--choices t3-shell-acp-test--sessions t)))))

(ert-deftest t3-shell-acp-annotation ()
  "The annotation names the update time, the directory and the import state."
  (let ((choices (t3-shell-acp--choices t3-shell-acp-test--sessions)))
    (should (string-match-p "2026-11-20 10:00.*/w.*Import\\'" (t3-shell-acp--annotate (nth 0 choices))))
    (should (string-match-p "/w.*Imported\\'" (t3-shell-acp--annotate (nth 1 choices))))
    (should (string-match-p "History pending\\'" (t3-shell-acp--annotate (nth 2 choices))))))
