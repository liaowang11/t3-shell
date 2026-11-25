;;; shell-prompt-links.el --- T3 Shell: prompt links that resolve a repository and model; HTML paste -*- lexical-binding: t; -*-
;; Prompt links against a project whose origin is github.com/acme/fixture: copy-with-context names
;; the repository, provider and model; opening a repo= link drafts in that project with the
;; hinted Claude or Codex model (fake-codex.mjs); an unknown model falls back with stock's notice.
;; Then the HTML clipboard flavor: a copied prompt with a thread reference, pasted into the stock
;; web composer as text/plain only and as text/plain + text/html (web shots 03, 04; those web
;; assertions run only with T3_SCREENS_DIR).  The browser is never opened.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-links)

(defun t3-plinks-test-turn-done-p (buffer needle)
  "Non-nil once BUFFER's prompt containing NEEDLE has a completed reply and the shell is done."
  (let ((items (mapcar (lambda (row) (alist-get 'item row))
                       (alist-get 'visibleTurnItems (t3-shell-session-projection (t3-shell-test-session buffer))))))
    (when-let* ((tail (seq-drop-while (lambda (item) (not (and (equal "user_message" (alist-get 'type item))
                                                               (string-search needle (or (alist-get 'text item) "")))))
                                      items)))
      (and (seq-find (lambda (item) (and (equal "assistant_message" (alist-get 'type item))
                                         (equal "completed" (alist-get 'status item))))
                     (cdr tail))
           (eq 'done (t3-shell-test-status buffer))))))

(defun t3-plinks-test-call (function &rest args)
  "Call FUNCTION with ARGS and a callback; wait for it and return its result or signal its failure."
  (let (done result failure)
    (apply function (append args (list (lambda (value problem) (setq done t result value failure problem)))))
    (t3-shell-test-wait (format "%s" function) (lambda () done) 60)
    (when failure (error "%s: %s" function failure))
    result))

(defun t3-plinks-test-input (buffer)
  (with-current-buffer buffer (buffer-substring-no-properties t3-shell--input-start (point-max))))

(defun t3-plinks-test-open (link)
  "Open prompt LINK; return (BUFFER . NOTICES), NOTICES being the messages it showed."
  (let* ((notices nil)
         (buffer (cl-letf* ((real (symbol-function 'message))
                            ((symbol-function 'message)
                             (lambda (format &rest args)
                               (when format (push (apply #'format-message format args) notices))
                               (apply real format args))))
                   (t3-plinks-test-call #'t3-shell-links-open link))))
    ;; The draft fills its settings from T3's launch defaults asynchronously.
    (accept-process-output nil 0.5)
    (cons buffer notices)))

(defun t3-plinks-test-draft (buffer)
  (t3-shell-session-draft (t3-shell-test-session buffer)))

(defun t3-plinks-test-show (buffer)
  (switch-to-buffer buffer)
  (delete-other-windows)
  (goto-char (point-max)))

(t3-shell-test-run
 (lambda ()
   (let* ((kill-ring nil) (interprogram-cut-function nil) (interprogram-paste-function nil)
          (browse-url-browser-function (lambda (url &rest _) (error "Opened %s in the browser" url)))
          (env (t3-shell-test-connect))
          (root (getenv "T3_TEST_LINKS"))
          (project (t3-shell-test-project env root))
          options claude-model shell)
     ;; Stock derives the repository from the origin remote, and probes the fake Codex.
     (t3-shell-test-wait "the project's repository identity"
                         (lambda () (alist-get 'repositoryIdentity
                                               (seq-find (lambda (p) (equal project (alist-get 'id p))) (t3-shell-projects env))))
                         30)
     (t3-shell-test-wait "a ready Codex catalog"
                         (lambda ()
                           (setq options (t3-shell-request-sync env "launch-options" `((projectId . ,project)) 10))
                           (seq-find (lambda (m) (and (equal "codex" (alist-get 'instanceId m))
                                                      (equal "fake-codex-mini" (alist-get 'model m))))
                                     (alist-get 'models options)))
                         60)
     ;; A provider-only hint gives Claude's default model; the seed thread uses another one, so
     ;; a model hint that silently fell back to the provider default would show.
     (let* ((probe (car (t3-plinks-test-open "t3code://new?prompt=Provider+only&provider=claudeAgent")))
            (claude-default (alist-get 'model (plist-get (t3-plinks-test-draft probe) :model-selection))))
       (unless (equal "claudeAgent" (alist-get 'instanceId (plist-get (t3-plinks-test-draft probe) :model-selection)))
         (error "A provider-only Claude hint drafted %S" (t3-plinks-test-draft probe)))
       (kill-buffer probe)
       (setq claude-model (alist-get 'model (seq-find (lambda (m) (and (equal "claudeAgent" (alist-get 'instanceId m))
                                                                       (not (equal (alist-get 'model m) claude-default))))
                                                      (alist-get 'models options))))
       (unless claude-model (error "No second Claude model in %S" (alist-get 'models options)))
       (princ (format "Project %s has a repository identity; Codex is ready; Claude's default is %s, the seed thread uses %s.\n"
                      project claude-default claude-model)))
     (setq shell (t3-shell-new env project `(:runtime-mode "full-access"
                                             :model-selection ((instanceId . "claudeAgent") (model . ,claude-model)))
                               t))
     (t3-shell-test-type shell "Review the fixture repository")
     (t3-shell-test-wait "the seed turn" (lambda () (t3-plinks-test-turn-done-p shell "Review the fixture repository")) 120)

     ;; Copy with context: the link names the repository, the thread's provider and model.
     (let* ((rows (length (t3-shell-row-list env)))
            (link (with-current-buffer shell
                    (goto-char (point-min))
                    (search-forward "Review the fixture repository")
                    (t3-plinks-test-call #'t3-shell-links-copy-prompt-link t)))
            (expected (concat "https://app.t3.codes/new?prompt=Review+the+fixture+repository&repo=acme%2Ffixture"
                              "&provider=claudeAgent&model=" (url-hexify-string claude-model))))
       (unless (and (equal expected link) (equal link (current-kill 0 t)))
         (error "Copy with context gave %S, expected %S" link expected))
       (princ (format "Copied with context: %s\n" link))
       ;; Opening it drafts in the repository's project with the hinted Claude model, unsent.
       (pcase-let ((`(,draft . ,notices) (t3-plinks-test-open link)))
         (let ((settings (t3-plinks-test-draft draft)))
           (unless (and (equal project (plist-get settings :project-id))
                        (equal `((instanceId . "claudeAgent") (model . ,claude-model))
                               (seq-sort-by #'car #'string< (plist-get settings :model-selection)))
                        (equal "Review the fixture repository" (t3-plinks-test-input draft))
                        (null (t3-shell-session-thread-id (t3-shell-test-session draft)))
                        (not (seq-find (lambda (n) (string-search "linked" n)) notices)))
             (error "The repo link opened %S with %S (notices %S)" (t3-plinks-test-input draft) settings notices)))
         (t3-plinks-test-show draft)
         (t3-stock-snap "01-repo-link" :path (substring link (length "https://app.t3.codes")) :waitText "Review the fixture repository")
         (princ "Opening it drafted in the acme/fixture project with the hinted Claude model and no notice.\n"))
       ;; A Codex model hint resolves on the ready fake Codex instance.
       (let ((codex-link "https://app.t3.codes/new?prompt=Ask+Codex+about+the+fixture&repo=acme%2Ffixture&provider=codex&model=fake-codex-mini"))
         (pcase-let ((`(,draft . ,notices) (t3-plinks-test-open codex-link)))
           (let ((settings (t3-plinks-test-draft draft)))
             (unless (and (equal project (plist-get settings :project-id))
                          (equal '((instanceId . "codex") (model . "fake-codex-mini"))
                                 (seq-sort-by #'car #'string< (plist-get settings :model-selection)))
                          (equal "Ask Codex about the fixture" (t3-plinks-test-input draft))
                          (not (seq-find (lambda (n) (string-search "linked" n)) notices)))
               (error "The Codex link opened %S with %S (notices %S)" (t3-plinks-test-input draft) settings notices)))
           (t3-plinks-test-show draft)
           (t3-stock-snap "02-codex-hint" :path (substring codex-link (length "https://app.t3.codes")) :waitText "Ask Codex about the fixture")
           (princ "A provider=codex&model=fake-codex-mini link drafted in the project on Codex's fake-codex-mini.\n")))
       ;; A model Codex lacks: stock's provider default and its notice.
       (pcase-let ((`(,draft . ,notices) (t3-plinks-test-open "t3code://new?prompt=Unknown+model&repo=acme%2Ffixture&provider=codex&model=no-such-model")))
         (let ((settings (t3-plinks-test-draft draft)))
           (unless (and (equal '((instanceId . "codex") (model . "fake-codex-main"))
                               (seq-sort-by #'car #'string< (plist-get settings :model-selection)))
                        (member "The linked model is unavailable; using the provider’s default model." notices))
             (error "The unknown-model link gave %S (notices %S)" settings notices))
           (kill-buffer draft)
           (princ "An unknown Codex model fell back to fake-codex-main with stock's notice.\n")))
       (t3-shell-refresh-rows env)
       (accept-process-output nil 0.5)
       (unless (= rows (length (t3-shell-row-list env))) (error "Opening prompt links created a thread")))

     ;; HTML paste.  A second thread's prompt carries a thread reference to the seed thread
     ;; (a copied thread link, yanked and sent).  Stock's composer imports thread records from a
     ;; paste's context fragment (it drops mention records), so this is the kind that shows it.
     (let* ((seed (t3-shell-session-thread-id (t3-shell-test-session shell)))
            (target (t3-shell-new env project `(:runtime-mode "full-access"
                                                :model-selection ((instanceId . "claudeAgent") (model . ,claude-model)))
                                  t)))
       (t3-plinks-test-call #'t3-shell-links-copy-thread-link-of env seed)
       (with-current-buffer target
         (goto-char (point-max))
         (insert "Reply only OK. Reference: ")
         (t3-plinks-test-call #'t3-shell-links-yank)
         (call-interactively #'t3-shell-return))
       (t3-shell-test-wait "the reference turn" (lambda () (t3-plinks-test-turn-done-p target "Reply only OK. Reference:")) 120)
       ;; Copy that prompt: its text/html flavor is the helper's (stock's) encoding, unchanged.
       (with-current-buffer target
         (goto-char (point-min))
         (search-forward "Reply only OK. Reference")
         (t3-plinks-test-call #'t3-shell-links-copy-message))
       (let* ((copied (current-kill 0 t))
              (text (substring-no-properties copied))
              (html (get-text-property 0 't3-shell-links-html copied))
              (converter (cddr (assq 'text/html selection-converter-alist)))
              (offered (and converter (cdr (funcall converter 'CLIPBOARD 'text/html copied))))
              (fragment (and (stringp html)
                             (string-match "\\`<pre data-t3-context-fragment=\"\\([^\"]+\\)\">" html)
                             (json-parse-string (decode-coding-string (url-unhex-string (match-string 1 html)) 'utf-8)
                                                :object-type 'alist :array-type 'list)))
              (record (car (alist-get 'records fragment))))
         (unless (and (stringp html) (equal (encode-coding-string html 'utf-8) offered)
                      (equal 1 (alist-get 'version fragment))
                      (equal (t3-shell-session-thread-id (t3-shell-test-session target))
                             (alist-get 'threadId (alist-get 'source fragment)))
                      (equal "thread" (alist-get 'kind record))
                      (equal seed (alist-get 'threadId record))
                      (string-search (format "](t3-context://v1/thread/%s)" (alist-get 'contextId record)) text))
           (error "The copied prompt's clipboard flavors are %S / %S" text html))
         (princ (format "Copied %S; its text/html flavor is the helper's %d-byte <pre data-t3-context-fragment> with the thread record.\n"
                        text (length offered)))
         ;; The stock web composer: text alone leaves an unresolved chip; with the HTML it resolves.
         (t3-stock-web-snap "03-paste-text-only" :path (t3-shell-test-web-path target) :paste (list text "") :pasteResolved :json-false)
         ;; Emacs's own paste (C-c M-y) of the same kill, beside the web paste of both flavors.
         (with-current-buffer target
           (goto-char (point-max))
           (t3-plinks-test-call #'t3-shell-links-yank)
           (let ((records (t3-shell-links-records (buffer-substring t3-shell--input-start (point-max)))))
             (unless (and (= 1 (length records)) (equal seed (alist-get 'threadId (car records))))
               (error "Yanking the copied prompt lost its reference: %S %S"
                      (buffer-substring t3-shell--input-start (point-max)) records))))
         (t3-plinks-test-show target)
         (t3-stock-snap "04-paste-html" :path (t3-shell-test-web-path target) :paste (list text html) :pasteResolved t)
         (princ "Pasted it into the stock web composer: text only left the reference unresolved, text plus HTML resolved it; C-c M-y kept it too.\n"))
       (with-current-buffer target (let ((inhibit-read-only t)) (delete-region t3-shell--input-start (point-max))))
       ;; A copied prompt with a file mention: stock's paste drops mention records, so both
       ;; composers show an "Unavailable context" chip and send the reference text as it is.
       (t3-shell-session-call (t3-shell-test-session target) "send"
                              `((text . "prompt links: read the mentioned file") (mentions . ["mention fixture.txt"])
                                (mentionWorkspace . ,root))
                              (lambda (_r failure) (when failure (error "mention send: %s" failure))))
       (t3-shell-test-wait "the mention turn" (lambda () (t3-plinks-test-turn-done-p target "prompt links: read the mentioned file")) 120)
       (with-current-buffer target
         (goto-char (point-min))
         (search-forward "prompt links: read the mentioned file")
         (t3-plinks-test-call #'t3-shell-links-copy-message))
       (let* ((copied (current-kill 0 t))
              (text (substring-no-properties copied))
              (html (get-text-property 0 't3-shell-links-html copied))
              (reference (and (string-match "\\[mention fixture.txt\\](t3-context://v1/mention/[^)]+)" text) (match-string 0 text))))
         (unless (and reference html) (error "The copied mention prompt is %S / %S" text html))
         (with-current-buffer target
           (goto-char (point-max))
           (t3-plinks-test-call #'t3-shell-links-yank)
           (goto-char t3-shell--input-start)
           (search-forward reference)
           (let ((chip (match-beginning 0)))
             (unless (and (equal "◌ mention fixture.txt" (substring-no-properties (or (get-text-property chip 'display) "")))
                          (equal "Unavailable context, mention fixture.txt" (get-text-property chip 'help-echo))
                          (null (t3-shell-links-records (buffer-substring t3-shell--input-start (point-max)))))
               (error "The pasted mention shows %S" (get-text-property chip 'display)))))
         (t3-plinks-test-show target)
         (t3-stock-snap "05-paste-mention" :path (t3-shell-test-web-path target) :paste (list text html) :pasteResolved :json-false)
         ;; What is sent is the reference text, without a record, as stock sends its unresolved chip.
         (let* ((prompts (lambda () (seq-filter (lambda (item) (and (equal "user_message" (alist-get 'type item))
                                                                     (string-search reference (or (alist-get 'text item) ""))))
                                                 (mapcar (lambda (row) (alist-get 'item row))
                                                         (alist-get 'visibleTurnItems (t3-shell-session-projection (t3-shell-test-session target)))))))
                (before (length (funcall prompts))))
           (with-current-buffer target (goto-char (point-max)) (call-interactively #'t3-shell-return))
           (t3-shell-test-wait "the pasted-mention turn"
                               (lambda () (and (> (length (funcall prompts)) before) (eq 'done (t3-shell-test-status target))))
                               120)
           (let ((sent (car (last (funcall prompts)))))
             (unless (and (equal text (alist-get 'text sent)) (null (alist-get 'records (alist-get 'context sent))))
               (error "The pasted mention sent %S" sent))
             (princ (format "Pasted a copied mention prompt: both composers show an unavailable chip; it sent %S with no record.\n"
                            (alist-get 'text sent)))))))
     (princ "PASS shell-prompt-links\n"))))
