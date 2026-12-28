;;; t3-shell-file-unit.el --- Remote file link preview and viewer tests -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 't3-shell)

(defmacro t3-shell-file-unit--with-env (env-var &rest body)
  "Bind a remote ENV-VAR with helper `remoteFileAccess' and clean up buffers."
  (declare (indent 1))
  `(let* ((before-buffers (buffer-list))
          (,env-var (t3-shell-env--make
                     :url "https://remote.invalid:3773"
                     :name "builder"
                     :id "remote-1"
                     :state 'connected
                     :helper-info '((helperProtocol . 3)
                                    (helperCapabilities . ((remoteFileAccess . t)))))))
     (unwind-protect
         (cl-letf (((symbol-function 't3-shell-env-local-p) (lambda (_) nil)))
           ,@body)
       (dolist (buf (buffer-list))
         (unless (memq buf before-buffers)
           (when (buffer-live-p buf) (kill-buffer buf)))))))

(ert-deftest t3-shell-file-workspace-relativization ()
  "Relativize strict in-workspace paths and reject boundaries and unsafe targets."
  ;; POSIX and CJK paths, including file:/// URLs and trailing workspace slashes.
  (should (equal "冬日看海.html"
                 (t3-shell-markdown--workspace-relative-path
                  "/Users/wliao/Projects/beihai-family-trip-2026/冬日看海.html"
                  "/Users/wliao/Projects/beihai-family-trip-2026"
                  "/Users/wliao/Projects/beihai-family-trip-2026/冬日看海.html")))
  (should (equal "冬日看海.html"
                 (t3-shell-markdown--workspace-relative-path
                  "/Users/wliao/Projects/beihai-family-trip-2026/冬日看海.html"
                  "/Users/wliao/Projects/beihai-family-trip-2026/"
                  "file:///Users/wliao/Projects/beihai-family-trip-2026/%E5%86%AC%E6%97%A5%E7%9C%8B%E6%B5%B7.html")))
  ;; Windows drive paths (case-insensitive drive/root + file:///C:/ form).
  (should (equal "src/main.el"
                 (t3-shell-markdown--workspace-relative-path
                  "C:\\Users\\bill\\Repo\\src\\main.el"
                  "c:/Users/bill/Repo"
                  "C:\\Users\\bill\\Repo\\src\\main.el")))
  (should (equal "src/main.el"
                 (t3-shell-markdown--workspace-relative-path
                  "/C:/Users/bill/Repo/src/main.el"
                  "c:\\Users\\bill\\Repo"
                  "file:///C:/Users/bill/Repo/src/main.el")))
  ;; Prefix collisions, exact workspace dir, bare roots, traversal, UNC, and schemes must fail.
  (should-not (t3-shell-markdown--workspace-relative-path
               "/Users/wliao/Projects/beihai-family-trip-2026-copy/a.html"
               "/Users/wliao/Projects/beihai-family-trip-2026"))
  (should-not (t3-shell-markdown--workspace-relative-path
               "/repo" "/repo"))
  (should-not (t3-shell-markdown--workspace-relative-path
               "/repo/" "/repo"))
  (should-not (t3-shell-markdown--workspace-relative-path
               "/tmp/a.txt" "/"))
  (should-not (t3-shell-markdown--workspace-relative-path
               "/tmp/a.txt" "///"))
  (should-not (t3-shell-markdown--workspace-relative-path
               "C:/a.txt" "C:/"))
  (should-not (t3-shell-markdown--workspace-relative-path
               "/repo/sub/../escape" "/repo"))
  (should-not (t3-shell-markdown--workspace-relative-path
               "\\\\server\\share\\file.txt" "\\\\server\\share"))
  (should-not (t3-shell-markdown--workspace-relative-path
               "//server/share/file.txt" "//server/share"))
  (should-not (t3-shell-markdown--workspace-relative-path
               "other/repo/file.txt" "/repo" "file://other/repo/file.txt"))
  (should-not (t3-shell-markdown--workspace-relative-path
               "/repo/file.txt" "/repo" "vscode://file/repo/file.txt"))
  ;; `t3-shell-markdown-open-destination' relativizes in-workspace links before resolve-file.
  (let* ((dir (make-temp-file "t3-ws-rel" t))
         (target (expand-file-name "src/app.el" dir))
         (seen nil))
    (unwind-protect
        (progn
          (make-directory (file-name-directory target) t)
          (with-temp-file target (insert "line1\nline2  target\n"))
          (save-window-excursion
            (t3-shell-markdown-open-destination
             "/remote/ws/src/app.el:2:7" nil
             (lambda (rel) (setq seen rel) target)
             nil "/remote/ws")
            (should (equal seen "src/app.el"))
            (should (equal (buffer-file-name) target))
            (should (= (line-number-at-pos) 2))
            (should (= (current-column) 6)))
          (should-error
           (t3-shell-markdown-open-destination
            "/remote/ws-other/src/app.el" nil
            (lambda (_rel) (ert-fail "Mapper called on prefix collision"))
            nil "/remote/ws")
           :type 'user-error))
      (when-let* ((buf (get-file-buffer target))) (kill-buffer buf))
      (delete-directory dir t))))

(ert-deftest t3-shell-file-legacy-helper-relativized-mapper ()
  "Legacy helpers without `remoteFileAccess' still strip workspace for local mapping."
  (let* ((dir (make-temp-file "t3-legacy-map" t))
         (target (expand-file-name "冬日看海.html" dir))
         (legacy-env (t3-shell-env--make :url "https://legacy.invalid" :id "leg-1"
                                         :state 'connected :helper-info nil))
         (seen nil))
    (unwind-protect
        (cl-letf (((symbol-function 't3-shell-env-local-p) (lambda (_) nil))
                  ((symbol-function 't3-shell-request)
                   (lambda (&rest _) (ert-fail "Legacy helper should not call file RPCs"))))
          (with-temp-file target (insert "<h1>1</h1>\n<h2>2</h2>\n<h3>  target</h3>\n"))
          (let ((t3-shell-remote-file-name-function
                 (lambda (env ws path)
                   (should (eq env legacy-env))
                   (should (equal ws "/remote/trip"))
                   (setq seen path)
                   (expand-file-name path dir))))
            (save-window-excursion
              (t3-shell-file-follow-remote
               "/remote/trip/冬日看海.html:3:5"
               legacy-env "leg-1" "th-1" "/remote/trip")
              (should (equal seen "冬日看海.html"))
              (should (equal (buffer-file-name) target))
              (should (= (line-number-at-pos) 3))
              (should (= (current-column) 4)))
            (should-error
             (t3-shell-file-follow-remote
              "/tmp/outside.html" legacy-env "leg-1" "th-1" "/remote/trip")
             :type 'user-error)))
      (when-let* ((buf (get-file-buffer target))) (kill-buffer buf))
      (delete-directory dir t))))

(ert-deftest t3-shell-file-remote-browser-preview-and-fallback ()
  "Preview extensions mint signed same-origin asset URLs and fall back cleanly."
  (t3-shell-file-unit--with-env env
    (let* ((dir (make-temp-file "t3-preview" t))
           (mapped (expand-file-name "guide.html" dir))
           (browsed nil)
           (calls nil)
           (t3-shell-remote-file-name-function
            (lambda (_ _ rel) (expand-file-name rel dir))))
      (unwind-protect
          (progn
            (with-temp-file mapped (insert "<p>local copy</p>\n"))
            (cl-letf (((symbol-function 'browse-url)
                       (lambda (url &rest _) (push url browsed)))
                      ((symbol-function 't3-shell-request)
                       (lambda (_env method params &optional cb _timeout)
                         (push (list method params) calls)
                         (let ((p (alist-get 'path params)))
                           (cond
                            ((equal p "evil.html")
                             (funcall cb '((url . "https://evil.invalid/api/assets/tok/evil.html")) nil))
                            ((equal p "cred.html")
                             (funcall cb '((url . "https://user@remote.invalid:3773/api/assets/tok/cred.html")) nil))
                            ((equal p "badpath.html")
                             (funcall cb '((url . "https://remote.invalid:3773/not-assets/x")) nil))
                            ((equal p "guide.html")
                             (funcall cb nil "preview unavailable"))
                            (t
                             (funcall cb `((url . ,(format "https://remote.invalid:3773/api/assets/tok/%s"
                                                           (file-name-nondirectory p))))
                                      nil)))))))
              ;; In-workspace HTML link uses workspace-relative path + insideWorkspace=t.
              (t3-shell-file-follow-remote
               "/Users/wliao/Projects/beihai-family-trip-2026/冬日看海.html"
               env "remote-1" "th-1" "/Users/wliao/Projects/beihai-family-trip-2026")
              (pcase-let ((`(,method ,params) (car calls)))
                (should (equal method "file-asset-url"))
                (should (equal (alist-get 'path params) "冬日看海.html"))
                (should (eq (alist-get 'insideWorkspace params) t))
                (should (equal (alist-get 'threadId params) "th-1")))
              (should (equal (car browsed)
                             "https://remote.invalid:3773/api/assets/tok/冬日看海.html"))
              ;; Out-of-workspace PDF uses insideWorkspace=:false and host path.
              (t3-shell-file-follow-remote
               "/tmp/report.pdf" env "remote-1" "th-1" "/Users/wliao/Projects/beihai-family-trip-2026")
              (pcase-let ((`(,method ,params) (car calls)))
                (should (equal method "file-asset-url"))
                (should (equal (alist-get 'path params) "/tmp/report.pdf"))
                (should (eq (alist-get 'insideWorkspace params) :false)))
              (should (equal (car browsed)
                             "https://remote.invalid:3773/api/assets/tok/report.pdf"))
              ;; Reject forged origin, userinfo URLs, and non-/api/assets/ paths.
              (let ((prev browsed))
                (t3-shell-file-follow-remote "evil.html" env "remote-1" "th-1" "/remote/ws")
                (t3-shell-file-follow-remote "cred.html" env "remote-1" "th-1" "/remote/ws")
                (t3-shell-file-follow-remote "badpath.html" env "remote-1" "th-1" "/remote/ws")
                (should (equal browsed prev)))
              ;; Failed asset preview falls back to opening the mapped local file.
              (save-window-excursion
                (t3-shell-file-follow-remote
                 "/remote/ws/guide.html" env "remote-1" "th-1" "/remote/ws")
                (should (equal (buffer-file-name) mapped)))))
        (when-let* ((buf (get-file-buffer mapped))) (kill-buffer buf))
        (delete-directory dir t)))))

(ert-deftest t3-shell-file-prompt-choice-with-prefix ()
  "Prefix argument presents an explicit action menu for mapped and unmapped links."
  (t3-shell-file-unit--with-env env
    (let* ((dir (make-temp-file "t3-prefix" t))
           (mapped (expand-file-name "index.html" dir))
           (offered nil)
           (calls nil)
           (choice "Open mapped file in Emacs")
           (t3-shell-remote-file-name-function
            (lambda (_ _ rel) (expand-file-name rel dir))))
      (unwind-protect
          (progn
            (with-temp-file mapped (insert "hello\n"))
            (cl-letf (((symbol-function 'completing-read)
                       (lambda (_prompt cands &rest _)
                         (setq offered cands)
                         choice))
                      ((symbol-function 't3-shell-request)
                       (lambda (_env method params &optional cb _timeout)
                         (push (list method params) calls)
                         (funcall cb '((contents . "<h1>Remote</h1>\n") (truncated . :false)) nil))))
              (save-window-excursion
                (t3-shell-file-follow-remote
                 "/remote/ws/index.html" env "remote-1" "th-1" "/remote/ws" nil t)
                (should (equal offered '("Preview in browser"
                                         "Open mapped file in Emacs"
                                         "View from T3"
                                         "Copy location"
                                         "Cancel")))
                (should (equal (buffer-file-name) mapped)))
              (setq choice "View from T3")
              (save-window-excursion
                (t3-shell-file-follow-remote
                 "index.html" env "remote-1" "th-1" "/remote/ws" nil t)
                (should (equal (car (car calls)) "file-read"))
                (should (string-prefix-p "*T3 File" (buffer-name))))
              (setq choice "Copy location")
              (t3-shell-file-follow-remote
               "/remote/ws/index.html:9" env "remote-1" "th-1" "/remote/ws" nil t)
              (should (equal (current-kill 0)
                             "Host: https://remote.invalid:3773 [remote-1]\nWorkspace: /remote/ws\nThread: th-1\nFile: index.html:9"))))
        (when-let* ((buf (get-file-buffer mapped))) (kill-buffer buf))
        (delete-directory dir t)))))

(ert-deftest t3-shell-file-read-only-viewer-keys-and-binary-fallback ()
  "Open unmapped remote files read-only without local vars, support keys, and handle binary_file."
  (t3-shell-file-unit--with-env env
    (defvar t3-shell-file-unit--poisoned nil)
    (setq t3-shell-file-unit--poisoned nil)
    (let* ((calls nil)
           (browsed nil)
           (t3-shell-remote-file-name-function nil))
      (cl-letf (((symbol-function 'browse-url)
                 (lambda (url &rest _) (push url browsed)))
                ((symbol-function 't3-shell-request)
                 (lambda (target method params &optional cb _timeout)
                   (push (list method params) calls)
                   (let ((p (alist-get 'path params)))
                     (cond
                      ((equal method "file-asset-url")
                       (funcall cb '((url . "https://remote.invalid:3773/api/assets/tok/a.bin")) nil))
                      ((equal p "/tmp/a.bin")
                       (setf (t3-shell-env-last-error-code target) "binary_file")
                       (funcall cb nil "This file contains binary data."))
                      ((equal p "/tmp/100%huge.log")
                       (funcall cb '((contents . "line1\nline2\n") (truncated . t)) nil))
                      (t
                       (funcall cb '((contents . "-*- eval: (setq t3-shell-file-unit--poisoned t) -*-\nline2  target\n")
                                     (truncated . :false))
                                nil)))))))
        ;; Unmapped workspace file with line/column + poison local variable string.
        (save-window-excursion
          (t3-shell-file-follow-remote
           "docs/guide.md#L2C3" env "remote-1" "th-1" "/remote/ws")
          (let ((buf (current-buffer)))
            (should (null (buffer-file-name buf)))
            (should buffer-read-only)
            (should t3-shell-remote-file-mode)
            (should-not t3-shell-file-unit--poisoned)
            (should (= (line-number-at-pos) 2))
            (should (= (current-column) 2))
            (should (string-search "[read-only]" header-line-format))
            ;; Reopening reuses the exact same viewer buffer.
            (t3-shell-file-follow-remote
             "/remote/ws/docs/guide.md#L2C3" env "remote-1" "th-1" "/remote/ws")
            (should (eq buf (current-buffer)))
            ;; Viewer keybindings: `g' refreshes, `w' copies location, `b' previews in browser.
            (let ((before (length calls)))
              (call-interactively #'t3-shell-remote-file-refresh)
              (should (= (length calls) (1+ before)))
              (should (equal (caar calls) "file-read")))
            (call-interactively #'t3-shell-remote-file-copy-location)
            (should (string-search "File: docs/guide.md#L2C3" (current-kill 0)))
            (call-interactively #'t3-shell-remote-file-preview)
            (should (equal (caar calls) "file-asset-url"))))
        ;; Truncated file and `%` escaping in header-line + ~/ path support.
        (save-window-excursion
          (t3-shell-file-follow-remote "/tmp/100%huge.log" env "remote-1" "th-1" "/remote/ws")
          (should (string-search "[truncated]" header-line-format))
          (should (string-search "100%%huge.log" header-line-format)))
        (save-window-excursion
          (t3-shell-file-follow-remote "~/notes.txt" env "remote-1" "th-1" "/remote/ws")
          (should (equal (alist-get 'path (cadr (car calls))) "~/notes.txt")))
        ;; binary_file offers Preview in browser -> calls file-asset-url -> browse-url.
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (&rest _) "Preview in browser")))
          (t3-shell-file-follow-remote "/tmp/a.bin" env "remote-1" "th-1" "/remote/ws")
          ;; The prompt waits until the reply's callback has returned.
          (let ((deadline (+ (float-time) 2)))
            (while (and (equal (caar calls) "file-read") (< (float-time) deadline))
              (accept-process-output nil 0.02)))
          (should (equal (caar calls) "file-asset-url"))
          (should (equal (car browsed)
                         "https://remote.invalid:3773/api/assets/tok/a.bin")))))))

;; Helper replies run inside its process filter, where a minibuffer prompt is unsafe: the
;; binary-file choice must wait until the reply's callback has returned.
(defvar t3-shell-file-unit--in-reply nil "Non-nil while a stubbed helper reply runs.")
(ert-deftest t3-shell-file-binary-prompt-runs-outside-the-reply ()
  (t3-shell-file-unit--with-env env
    (let ((t3-shell-remote-file-name-function nil)
          prompted browsed)
      (cl-letf (((symbol-function 'browse-url) (lambda (url &rest _) (push url browsed)))
                ((symbol-function 'completing-read)
                 (lambda (&rest _) (setq prompted (if t3-shell-file-unit--in-reply 'inside 'outside)) "Preview in browser"))
                ((symbol-function 't3-shell-request)
                 (lambda (target method _params &optional cb _timeout)
                   (let ((t3-shell-file-unit--in-reply t))
                     (if (equal method "file-asset-url")
                         (funcall cb '((url . "https://remote.invalid:3773/api/assets/tok/a.bin")) nil)
                       (setf (t3-shell-env-last-error-code target) "binary_file")
                       (funcall cb nil "This file contains binary data."))))))
        (t3-shell-file-follow-remote "/tmp/a.bin" env "remote-1" "th-1" "/remote/ws")
        (let ((deadline (+ (float-time) 2)))
          (while (and (not browsed) (< (float-time) deadline))
            (accept-process-output nil 0.02)))
        (should (eq prompted 'outside))
        (should (equal browsed '("https://remote.invalid:3773/api/assets/tok/a.bin")))))))

(ert-deftest t3-shell-file-security-and-stale-owner-rejections ()
  "Reject unsafe remote targets, stale owner-id sync links, and stale async replies."
  (t3-shell-file-unit--with-env env
    (let ((browsed nil)
          (pending-cb nil)
          (t3-shell-remote-file-name-function (lambda (&rest _) (ert-fail "Mapper called"))))
      (cl-letf (((symbol-function 'browse-url)
                 (lambda (url &rest _) (push url browsed)))
                ((symbol-function 't3-shell-request)
                 (lambda (_env _method _params &optional cb _timeout)
                   (setq pending-cb cb))))
        (dolist (bad '("\\\\server\\docs"
                       "//server/docs"
                       "file://host/docs"
                       "vscode://file/docs"
                       "../escape"
                       "/foo/../escape"
                       "/"))
          (should-error
           (t3-shell-file-follow-remote bad env "remote-1" "th-1" "/remote/ws")
           :type 'user-error)
          (should-not pending-cb))
        ;; Mismatched owner-id cannot query remote host files.
        (should-error
         (t3-shell-file-follow-remote "/tmp/secret.txt" env "other-host" "th-1" "/remote/ws")
         :type 'user-error)
        (should-not pending-cb)
        ;; Async reply arriving after env disconnects/replaces host id is ignored.
        (let ((t3-shell-remote-file-name-function nil))
          (t3-shell-file-follow-remote "/remote/ws/preview.html" env "remote-1" "th-1" "/remote/ws")
          (should pending-cb)
          (setf (t3-shell-env-id env) "remote-2")
          (funcall pending-cb '((url . "https://remote.invalid:3773/api/assets/tok/preview.html")) nil)
          (should-not browsed)
          ;; Stale read reply never creates a buffer.
          (setf (t3-shell-env-id env) "remote-1")
          (setq pending-cb nil)
          (let ((before (length (buffer-list))))
            (t3-shell-file-follow-remote "/tmp/secret.txt" env "remote-1" "th-1" "/remote/ws")
            (should pending-cb)
            (setf (t3-shell-env-handshake-in-flight env) t)
            (funcall pending-cb '((contents . "secret") (truncated . :false)) nil)
            (should (= (length (buffer-list)) before))))))))

;; A buffer already on screen keeps its window's own point.
(ert-deftest t3-shell-file-second-link-moves-a-displayed-remote-file ()
  (let ((env (t3-shell-env--make
              :url "https://remote.invalid:3773" :name "builder" :id "remote-1" :state 'connected
              :helper-info '((helperProtocol . 3) (helperCapabilities . ((remoteFileAccess . t))))))
        (contents (mapconcat (lambda (i) (format "line %d" i)) (number-sequence 1 100) "\n"))
        (configuration (current-window-configuration))
        file)
    (unwind-protect
        (cl-letf (((symbol-function 't3-shell-env-local-p) (lambda (_) nil))
                  ((symbol-function 't3-shell-request)
                   (lambda (_env _method _params &optional callback _timeout)
                     (funcall callback `((contents . ,contents)) nil))))
          (delete-other-windows)
          (t3-shell-file-follow-remote "src/a.txt:10" env "remote-1" "t1" "/repo")
          (setq file (window-buffer))
          (should (= 10 (line-number-at-pos (window-point))))
          (when (one-window-p) (split-window))
          (other-window 1)
          (switch-to-buffer "*scratch*")
          (t3-shell-file-follow-remote "src/a.txt:70" env "remote-1" "t1" "/repo")
          (should (eq file (window-buffer)))
          (should (= 70 (line-number-at-pos (window-point)) (line-number-at-pos))))
      (set-window-configuration configuration)
      (when (buffer-live-p file) (kill-buffer file)))))

(ert-deftest t3-shell-file-opens-a-line-outside-the-narrowing ()
  (let ((file (make-temp-file "t3-narrow" nil ".txt" (mapconcat (lambda (n) (format "line %d\n" n)) (number-sequence 1 50)))))
    (unwind-protect
        (save-window-excursion
          (with-current-buffer (find-file-noselect file) (narrow-to-region 1 20))
          (t3-shell-file--open-mapped file 40 nil nil)
          (should (equal "line 40" (buffer-substring (pos-bol) (pos-eol)))))
      (when-let* ((buffer (find-buffer-visiting file))) (kill-buffer buffer))
      (delete-file file))))

(ert-deftest t3-shell-file-refresh-of-a-narrowed-file-keeps-its-line ()
  (with-temp-buffer
    (insert "one\ntwo\nthree\nfour\n")
    (t3-shell-remote-file-mode)
    (let ((env (t3-shell-env--make :url "u" :id "e" :state 'connected)) line)
      (setq t3-shell-file--remote-context (list :env env :owner-id "e" :path "a" :workspace "/w"))
      (goto-char (point-min))
      (forward-line 2)
      (narrow-to-region (point) (point-max))
      (cl-letf (((symbol-function 't3-shell-file--view-remote) (lambda (&rest args) (setq line (nth 8 args)))))
        (t3-shell-remote-file-refresh))
      (should (equal 3 line)))))

(ert-deftest t3-shell-file-keys-reach-evil-at-once ()
  "Evil takes up a minor mode's keys only when told to, or when its state changes."
  (dolist (evil '(nil t))
    (with-temp-buffer
      (defvar evil-local-mode)
      (let ((evil-local-mode evil) (told 0))
        (cl-letf (((symbol-function 'evil-normalize-keymaps) (lambda (&rest _) (cl-incf told))))
          (t3-shell-remote-file-mode 1)
          (should (= told (if evil 1 0))))))))

(provide 't3-shell-file-unit)
;;; t3-shell-file-unit.el ends here
