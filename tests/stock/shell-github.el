;;; shell-github.el --- T3 Shell: hosted clone and GitHub PR prompt links on a fake GitHub -*- lexical-binding: t; -*-
;; Stock routes GitHub through the fake `gh' and fake API of shell-github.setup.sh, so nothing
;; leaves the machine. Only `completing-read', `read-string' and `yes-or-no-p' answers are stubbed.
;; (a) A prompt link with pr=…/pull/7 asks to check out the PR, prepares a worktree on the PR's
;;     head (fetched from the fork's clone URL), and the draft's first send creates a thread linked
;;     to the PR, whose snapshot stock then fills: the same link opens that thread without asking.
;; (b) `H' in the project index lists GitHub as authenticated, looks up example/hosted, clones it
;;     on the server, and the index lists the new project. It runs second so that stock's
;;     "Cloned" toast does not cover the web shots of (a).
;; (c) The stock web client's view of the same moments (01-04).
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-projects)
(require 't3-shell-links)

(defun t3-github-test-entry (index root)
  "INDEX's checkout entry at ROOT."
  (seq-find (lambda (e) (equal (file-truename root) (file-truename (alist-get 'workspaceRoot (cdr e)))))
            (buffer-local-value 't3-shell-projects--data index)))

(defun t3-github-test-requests ()
  "The fake GitHub's request log."
  (with-temp-buffer
    (insert-file-contents (getenv "T3_TEST_GITHUB_LOG"))
    (mapcar (lambda (line) (json-parse-string line :object-type 'alist :false-object nil))
            (split-string (buffer-string) "\n" t))))

(defun t3-github-test-requested (method path &optional operation)
  "Non-nil when the fake GitHub saw an authorized METHOD PATH (GraphQL OPERATION)."
  (seq-find (lambda (r) (and (equal method (alist-get 'method r)) (equal path (alist-get 'path r))
                             (alist-get 'authorized r)
                             (or (null operation) (equal operation (alist-get 'operation r)))))
            (t3-github-test-requests)))

(defun t3-github-test-call (function &rest args)
  "Call FUNCTION with ARGS and a callback; wait for it and return its result or signal its failure."
  (let (done result failure)
    (apply function (append args (list (lambda (value problem) (setq done t result value failure problem)))))
    (t3-shell-test-wait (format "%s" function) (lambda () done) 90)
    (when failure (error "%s: %s" function failure))
    result))

(defun t3-github-test-git (dir &rest args)
  (with-temp-buffer
    (unless (zerop (apply #'call-process "git" nil t nil "-C" dir args))
      (error "git %S in %s failed: %s" args dir (buffer-string)))
    (string-trim (buffer-string))))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect))
          (fixture-root (file-truename (getenv "T3_TEST_FIXTURE")))
          (destination (getenv "T3_TEST_CLONE_DESTINATION"))
          (index (save-window-excursion (t3-shell-projects-index)))
          offered cloned)
     (switch-to-buffer index)
     (delete-other-windows)
     (t3-shell-test-wait "the fixture project" (lambda () (t3-github-test-entry index fixture-root)) 30)

     ;; (a) A PR prompt link: confirm, worktree on the PR head, first send links the thread.
     (let* ((link "https://app.t3.codes/new?prompt=Review+this+pull+request.&pr=https%3A%2F%2Fgithub.com%2Fexample%2Ffixture%2Fpull%2F7")
            (asked nil)
            (web-new (concat "/new?prompt=Review+this+pull+request.&pr=" (url-hexify-string "https://github.com/example/fixture/pull/7")))
            (draft (cl-letf (((symbol-function 'yes-or-no-p)
                              (lambda (prompt)
                                (push prompt asked)
                                (message "%s(yes or no) " prompt)
                                (t3-stock-snap "01-pr-confirm" :path web-new :waitText "Check out" :settle 3000)
                                t)))
                     (t3-github-test-call #'t3-shell-links-open link)))
            (session (t3-shell-test-session draft))
            (strategy (plist-get (t3-shell-session-draft session) :workspace-strategy))
            (worktree (alist-get 'worktreePath strategy))
            thread-id)
       (unless (equal '("Check out https://github.com/example/fixture/pull/7 in a new T3 worktree? ") asked)
         (error "The PR link asked %S" asked))
       (unless (and (equal "existing_worktree" (alist-get 'type strategy)) worktree (file-directory-p worktree))
         (error "The PR draft's workspace is %S" strategy))
       (unless (equal (getenv "T3_TEST_PR_HEAD_OID") (t3-github-test-git worktree "rev-parse" "HEAD"))
         (error "The PR worktree is not on the PR head"))
       (unless (file-exists-p (expand-file-name "PR.md" worktree)) (error "The PR worktree lacks the PR's file"))
       (unless (t3-github-test-requested "POST" "/graphql" "PullRequestByNumber") (error "Stock did not read the PR from the fake GitHub"))
       (unless (t3-github-test-requested "GET" "/repos/contributor/fixture") (error "Stock did not read the fork's clone URLs"))
       (unless (string-search (concat "worktree " (file-truename worktree) "\n")
                              (t3-github-test-git fixture-root "worktree" "list" "--porcelain"))
         (error "The PR worktree is not a worktree of the fixture project"))
       (princ (format "The PR link asked once and drafted a worktree on branch %s at the PR head (from the fork's file:// clone URL).\n"
                      (alist-get 'branch strategy)))
       (switch-to-buffer draft)
       (delete-other-windows)
       (message nil)
       (t3-stock-snap "02-pr-draft" :path web-new :clickText '("Check out") :waitText "t3code/pr-7/pr-head" :settle 3000)
       ;; Send the drafted prompt: the thread is created in the worktree and linked to the PR.
       (with-current-buffer draft (goto-char (point-max)) (call-interactively #'t3-shell-return))
       (t3-shell-test-wait "the PR thread" (lambda () (setq thread-id (t3-shell-session-thread-id session))) 60)
       (t3-shell-test-wait "the reply" (lambda () (t3-shell-test-text draft "GITHUB-ACK reply.")) 90)
       (let ((row (t3-shell-row env thread-id)))
         (unless (equal (file-truename worktree) (file-truename (alist-get 'worktreePath row)))
           (error "The thread's worktree is %S" (alist-get 'worktreePath row)))
         (let ((link (car (append (alist-get 'pullRequests row) nil))))
           (unless (and (equal "example/fixture" (alist-get 'repository link)) (equal 7 (alist-get 'number link))
                        (equal "manual" (alist-get 'source link)))
             (error "The thread's PR links are %S" (alist-get 'pullRequests row)))))
       ;; Stock then reads the PR's summary from the fake GitHub into the link's snapshot.
       (t3-shell-test-wait "the PR snapshot"
                           (lambda () (equal "Fixture pull request"
                                             (alist-get 'title (alist-get 'snapshot (car (append (alist-get 'pullRequests (t3-shell-row env thread-id)) nil))))))
                           60)
       ;; The shell header shows the linked PR as stock's thread panel does, and opens it.
       (let (opened)
         (t3-shell-test-wait "the header's pull request"
                             (lambda () (with-current-buffer draft
                                          (string-search "➤ #7: Fixture pull request · Open ➤"
                                                         (substring-no-properties (t3-shell--header-line)))))
                             30)
         (let ((browse-url-browser-function (lambda (url &rest _) (setq opened url))))
           (with-current-buffer draft (t3-shell-open-pull-request)))
         (unless (equal "https://github.com/example/fixture/pull/7" opened)
           (error "The header's pull request opened %S" opened))
         (princ "The shell header shows #7: Fixture pull request · Open and opens its URL.\n"))
       (t3-stock-snap "03-pr-thread" :path (t3-shell-test-web-path draft) :settle 3000)
       (let ((again (t3-github-test-call #'t3-shell-links-open link)))
         (unless (eq again draft) (error "The PR link opened %S, not its linked thread" again)))
       (princ "The first send created a thread in the worktree linked to example/fixture#7 (snapshot \"Fixture pull request\"); the same PR link then opened that thread without asking.\n"))

     ;; (b) H: the host picker shows GitHub authenticated; lookup and clone run on the server.
     (let ((strings (list "example/hosted" destination "Hosted project")))
       (cl-letf (((symbol-function 'completing-read)
                  (lambda (_prompt choices &rest _)
                    (setq offered (mapcar #'car choices))
                    (or (seq-find (lambda (c) (string-prefix-p "GitHub " c)) offered) (error "No GitHub host in %S" offered))))
                 ((symbol-function 'read-string)
                  (lambda (prompt &rest _) (or (pop strings) (error "Unexpected prompt %s" prompt)))))
         (t3-shell-test-key index "H")))
     (unless (equal '("GitHub (github, authenticated)") offered)
       (error "H offered hosts %S" offered))
     (unless (t3-github-test-requested "GET" "/repos/example/hosted") (error "The lookup did not reach the fake GitHub"))
     (let ((clones (get-buffer t3-shell-projects--clones-buffer-name)))
       (unless clones (error "H did not open the clone list"))
       (t3-shell-test-wait "the hosted clone to finish"
                           (lambda () (seq-find (lambda (row) (and (equal "done" (aref (cadr row) 1))
                                                                   (equal (file-truename destination) (file-truename (aref (cadr row) 0)))))
                                                (buffer-local-value 'tabulated-list-entries clones)))
                           60))
     (t3-shell-test-wait "the cloned project" (lambda () (setq cloned (t3-github-test-entry index destination))) 30)
     (unless (equal "Hosted project" (alist-get 'title (cdr cloned))) (error "Clone title: %S" (alist-get 'title (cdr cloned))))
     (unless (equal "hosted" (with-temp-buffer (insert-file-contents (expand-file-name "README.md" destination)) (string-trim (buffer-string))))
       (error "The clone has the wrong content"))
     (switch-to-buffer index)
     (delete-other-windows)
     (display-buffer t3-shell-projects--clones-buffer-name)
     (t3-stock-snap "04-hosted-clone" :path "/settings/source-control")
     (princ (format "H offered %S, looked up example/hosted on the fake GitHub and cloned it; the index lists \"Hosted project\".\n" offered))

     (princ "PASS shell-github\n"))))
