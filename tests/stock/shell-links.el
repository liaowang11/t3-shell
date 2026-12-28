;;; shell-links.el --- T3 Shell links, copy and quote against two stock servers -*- lexical-binding: t; -*-
;; Ports the user-visible checks of the old copy-thread-outputs, copy-context, assistant-citation,
;; reply-response, paste-thread-reference, prompt-links and cross-environment-links scenarios.
;; Only `yes-or-no-p' answers are stubbed; every request goes to the real servers.
;; Also: chips and cards in sent prompts (RET opens them), copy-with-context of a paged prompt with
;; a file mention, Org links and bookmarks.  The browser is never opened.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-links)
(require 'ol)
(require 'bookmark)

(defun t3-links-test-projection-items (buffer)
  (alist-get 'visibleTurnItems (t3-shell-session-projection (t3-shell-test-session buffer))))

(defun t3-links-test-item (buffer type needle)
  "The first projected TYPE item in BUFFER whose text contains NEEDLE."
  (seq-find (lambda (item) (and (equal type (alist-get 'type item))
                                (string-search needle (or (alist-get 'text item) ""))))
            (mapcar (lambda (row) (alist-get 'item row)) (t3-links-test-projection-items buffer))))

(defun t3-links-test-turn-done-p (buffer needle)
  "Non-nil once BUFFER's prompt containing NEEDLE has a completed reply and the shell is done."
  (let ((items (mapcar (lambda (row) (alist-get 'item row)) (t3-links-test-projection-items buffer))))
    (when-let* ((tail (seq-drop-while (lambda (item) (not (and (equal "user_message" (alist-get 'type item))
                                                               (string-search needle (or (alist-get 'text item) "")))))
                                      items)))
      (and (seq-find (lambda (item) (and (equal "assistant_message" (alist-get 'type item))
                                         (equal "completed" (alist-get 'status item))))
                     (cdr tail))
           (eq 'done (t3-shell-test-status buffer))))))

(defun t3-links-test-turn (buffer text)
  "Send TEXT from BUFFER and wait for its turn to finish."
  (t3-shell-test-type buffer text)
  (t3-shell-test-wait (format "the turn %S" text) (lambda () (t3-links-test-turn-done-p buffer text)) 120))

(defun t3-links-test-input (buffer)
  (with-current-buffer buffer (buffer-substring-no-properties t3-shell--input-start (point-max))))

(defun t3-links-test-clear-input (buffer)
  (with-current-buffer buffer (let ((inhibit-read-only t)) (delete-region t3-shell--input-start (point-max)))))

(defun t3-links-test-call (function &rest args)
  "Call FUNCTION with ARGS and a callback; wait for it and return its result or signal its failure."
  (let (done result failure)
    (apply function (append args (list (lambda (value problem) (setq done t result value failure problem)))))
    (t3-shell-test-wait (format "%s" function) (lambda () done) 60)
    (when failure (error "%s: %s" function failure))
    result))

(defun t3-links-test-failure (function &rest args)
  "Call FUNCTION with ARGS and a callback that must report a failure; return it."
  (let (done failure)
    (apply function (append args (list (lambda (_value problem) (setq done t failure problem)))))
    (t3-shell-test-wait (format "%s to fail" function) (lambda () done) 60)
    (or failure (error "%s did not fail" function))))

(defun t3-links-test-fragment (copied)
  "The structured fragment of kill COPIED's HTML clipboard flavor, as stock T3 would read it."
  (let* ((converter (cddr (assq 'text/html selection-converter-alist)))
         (html (and converter (decode-coding-string (cdr (funcall converter 'CLIPBOARD 'text/html copied)) 'utf-8))))
    (when (and html (string-match "data-t3-context-fragment=\"\\([^\"]+\\)\"" html))
      (json-parse-string (decode-coding-string (url-unhex-string (match-string 1 html)) 'utf-8)
                         :object-type 'alist :array-type 'list))))

(defun t3-links-test-reopen (env buffer)
  "Kill BUFFER and open its thread again on its bounded first window; return the new buffer."
  (let ((id (t3-shell-session-thread-id (t3-shell-test-session buffer))))
    (kill-buffer buffer)
    (let ((new (t3-shell-open-thread env id t)))
      (t3-shell-test-wait "the reopened thread" (lambda () (t3-links-test-projection-items new)) 60)
      new)))

(defun t3-links-test-at-point (buffer)
  (with-current-buffer buffer (buffer-substring-no-properties (point) (min (point-max) (+ (point) 30)))))

(defun t3-links-test-link-at-point () (t3-shell-links--link-at-point))

(defun t3-links-test-show ()
  "Show the current buffer in the selected window with point on screen, for a snapshot."
  (let ((pos (point)))
    (switch-to-buffer (current-buffer))
    (set-window-point (selected-window) pos)
    (recenter)))

(defun t3-links-test-connect-second ()
  (let (env failure done)
    (t3-shell-connect (getenv "T3_TEST_SECOND_URL")
                      (with-temp-buffer (insert-file-contents (getenv "T3_TEST_SECOND_TOKEN_FILE"))
                                        (string-trim (buffer-string)))
                      "second" (lambda (e f) (setq env e failure f done t)))
    (t3-shell-test-wait "second connect" (lambda () done) 30)
    (when failure (error "second connect: %s" failure))
    (t3-shell-test-wait "second projects" (lambda () (t3-shell-projects env)) 30)
    env))

(t3-shell-test-run
 (lambda ()
   (let* ((kill-ring nil) (interprogram-cut-function nil) (interprogram-paste-function nil)
          (browse-url-browser-function (lambda (url &rest _) (error "Opened %s in the browser" url)))
          (bookmark-alist nil) (bookmark-save-flag nil) (org-stored-links nil)
          (main (t3-shell-test-connect))
          (second (t3-links-test-connect-second))
          (project (t3-shell-test-project main (getenv "T3_TEST_LINKS")))
          (source (t3-shell-new main project '(:runtime-mode "full-access") t))
          source-id amber-message mention-message target)
     ;; A long thread: a reply with amber-01, then enough turns to push it out of the first window.
     (t3-links-test-turn source "links: give the token")
     (setq source-id (t3-shell-session-thread-id (t3-shell-test-session source))
           amber-message (alist-get 'messageId (or (t3-links-test-item source "assistant_message" "amber-01")
                                                   (error "The scripted reply has no row"))))
     ;; A prompt with a file mention, as the composer sends one (copy-context).
     (t3-shell-session-call (t3-shell-test-session source) "send"
                            `((text . "links: read the mentioned file") (mentions . ["mention fixture.txt"])
                              (mentionWorkspace . ,(getenv "T3_TEST_LINKS")))
                            (lambda (_r failure) (when failure (error "mention send: %s" failure))))
     (t3-shell-test-wait "the mention turn" (lambda () (t3-links-test-turn-done-p source "links: read the mentioned file")) 120)
     (setq mention-message (alist-get 'messageId (t3-links-test-item source "user_message" "links: read the mentioned file")))
     (dotimes (i 11) (t3-links-test-turn source (format "links filler turn %02d" (1+ i))))
     (setq source (t3-links-test-reopen main source))
     (when (t3-shell-test-text source "amber-01") (error "amber-01 is still in the first history window"))
     (when (t3-shell-test-text source "read the mentioned file") (error "The mention prompt is still in the first window"))
     (princ "Seeded 13 turns; amber-01 and the mention prompt are outside the reopened thread's first window.\n")

     ;; copy-context: the paged-out prompt with a file mention copies with its context and source.
     (t3-links-test-call #'t3-shell-links-goto-message source mention-message)
     (with-current-buffer source
       (let* ((before (point))
              (stored (t3-links-test-item source "user_message" "links: read the mentioned file"))
              (shown (buffer-substring-no-properties
                      (point) (or (next-single-property-change (point) 't3-shell-row) (point-max)))))
         (unless (string-search "@mention fixture.txt" shown) (error "The mention chip is not shown: %S" shown))
         (t3-links-test-call #'t3-shell-links-copy-message)
         (let* ((copied (current-kill 0 t))
                (fragment (t3-links-test-fragment copied))
                (from (alist-get 'source fragment))
                (record (car (alist-get 'records fragment))))
           (unless (and (equal (alist-get 'text stored) (substring-no-properties copied))
                        (equal 1 (alist-get 'version fragment))
                        (equal (t3-shell-env-id main) (alist-get 'environmentId from))
                        (equal source-id (alist-get 'threadId from))
                        (equal mention-message (alist-get 'messageId from))
                        (equal "mention" (alist-get 'kind record))
                        (equal "mention fixture.txt" (alist-get 'path record))
                        (= before (point)))
             (error "Copy lost the paged prompt's text, mention or source: %S %S" (substring-no-properties copied) fragment))
           (princ (format "Copied the paged prompt %S (shown as %S) with its mention record (path %S) and source message.\n"
                          (substring-no-properties copied) (string-trim shown) (alist-get 'path record))))))
     (setq source (t3-links-test-reopen main source))

     ;; Org links and bookmarks: stored at the paged-out reply, followed after the shell is gone.
     (t3-links-test-call #'t3-shell-links-goto-message source amber-message)
     (let* ((org-link (with-current-buffer source (call-interactively #'org-store-link) (car (car org-stored-links))))
            (record (with-current-buffer source (bookmark-make-record))))
       (unless (equal org-link (format "t3-shell:%s?env=%s&message=%s" source-id (url-hexify-string (t3-shell-env-id main))
                                       (url-hexify-string amber-message)))
         (error "Org stored %S" org-link))
       (dolist (jump (list (lambda () (org-link-open-from-string (format "[[%s]]" org-link)))
                           (lambda () (bookmark-jump (cons "links bookmark" (cdr record))))))
         (kill-buffer source)
         (funcall jump)
         (setq source (or (t3-shell-find-session main source-id) (error "The link opened no shell")))
         (setq source (t3-shell-session-buffer source))
         (t3-shell-test-wait "the linked reply" (lambda () (with-current-buffer source (looking-at-p "amber-01"))) 30))
       (princ (format "Org link %s and bookmark %S each reopened the killed shell on amber-01.\n" org-link (car record))))
     (setq source (t3-links-test-reopen main source))

     ;; copy-thread-outputs: a hosted link with T3's thread reference, and the full transcript.
     (with-current-buffer source
       (let* ((before (point)) (rendered (buffer-string))
              (link (progn (setq kill-ring nil kill-ring-yank-pointer nil)
                           (call-interactively #'t3-shell-links-copy-thread-link)
                           (t3-shell-test-wait "the copied link" (lambda () kill-ring) 30)
                           (current-kill 0 t)))
              (record (car (alist-get 'records (t3-links-test-fragment link))))
              (export (t3-links-test-call #'t3-shell-links-copy-transcript))
              (lines (split-string export "\n" t)))
         (unless (and (string-prefix-p "https://app.t3.codes/threads/" link)
                      (equal "thread" (alist-get 'kind record)) (equal source-id (alist-get 'threadId record))
                      (equal (t3-shell-env-id main) (alist-get 'environmentId record))
                      (equal (t3-shell-session-title (t3-shell-test-session source)) (alist-get 'title record)))
           (error "Copy thread link lacks the stock thread reference: %S %S" (substring-no-properties link) record))
         (unless (and (equal export (current-kill 0 t)) (= before (point)) (equal rendered (buffer-string))
                      (seq-some (lambda (line) (equal amber-message (alist-get 'messageId (alist-get 'item (json-parse-string line :object-type 'alist)))))
                                (cdr lines)))
           (error "The transcript export missed older history or changed the view"))
         (princ (format "Copied %s with a thread reference (title %S); the JSON Lines export (%d lines) holds the paged-out reply.\n"
                        (substring-no-properties link) (alist-get 'title record) (length lines)))))
     (let ((source-link (current-kill 1 t)))

       ;; assistant-citation: quote the paged-out reply, then follow the quote from another thread.
       (t3-links-test-call #'t3-shell-links-goto-message source amber-message)
       (unless (equal "amber-01" (buffer-substring-no-properties (with-current-buffer source (point))
                                                                 (with-current-buffer source (+ 8 (point)))))
         (error "Going to the reply landed on %S" (t3-links-test-at-point source)))
       (let* ((start (with-current-buffer source (point)))
              (citation (with-current-buffer source (t3-links-test-call #'t3-shell-links-quote start (+ start 8) nil))))
         (setq target (t3-shell-new main project '(:runtime-mode "full-access") t))
         (unless (and (string-match-p "t3-citation://v1/" citation) (equal citation (t3-links-test-input source)))
           (error "Quoting did not put a citation in the prompt: %S" (t3-links-test-input source)))
         (t3-links-test-clear-input source)
         (t3-links-test-turn target (concat "Reply with OK. " citation))
         (setq source (t3-links-test-reopen main source))
         (when (t3-shell-test-text source "amber-01") (error "amber-01 is back in the first window"))
         (when (t3-shell-test-text target "t3-citation://") (error "The sent quote shows its raw link"))
         (with-current-buffer target
           (goto-char (point-min))
           (unless (re-search-forward "^T3> Reply with OK\\.\n❝ amber-01 is the citation token" nil t)
             (error "The sent quote has no card: %S" (buffer-string)))
           (goto-char (match-beginning 0))
           (search-forward "amber-01")
           (unless (eq #'t3-shell-links-open-chip (lookup-key (get-text-property (point) 'keymap) (kbd "RET")))
             (error "RET is not bound on the quote card"))
           (t3-links-test-show)
               (t3-stock-snap "01-quote-card" :path (t3-shell-test-web-path target) :waitText "Reply with OK.")
           (t3-links-test-call #'t3-shell-links-open-chip nil))
         (unless (with-current-buffer source (looking-at-p "amber-01"))
           (error "The quote landed on %S" (t3-links-test-at-point source)))
         (princ (format "Quoted amber-01 as %s…; following it from another thread paged the source in and landed on %S.\n"
                        (substring citation 0 (min 40 (length citation))) (t3-links-test-at-point source)))

         ;; reply-response: a structured response record, and the reference leads back to the response.
         (let* ((answer (car (last (seq-filter (lambda (item) (equal "assistant_message" (alist-get 'type item)))
                                               (mapcar (lambda (row) (alist-get 'item row)) (t3-links-test-projection-items source))))))
                (record (with-current-buffer source
                          (goto-char (point-min))
                          (t3-links-test-call #'t3-shell-links-goto-message source (alist-get 'messageId answer))
                          (t3-links-test-call #'t3-shell-links-reply))))
           (with-current-buffer source (goto-char (point-max)))
           (t3-links-test-turn source "REPLY-BODY why?")
           (let* ((reply (t3-links-test-item source "user_message" "REPLY-BODY"))
                  (stored (seq-find (lambda (r) (equal "response" (alist-get 'kind r))) (alist-get 'records (alist-get 'context reply)))))
             (unless (and stored (equal (alist-get 'messageId answer) (alist-get 'messageId (alist-get 'citation stored)))
                          (equal source-id (alist-get 'threadId (alist-get 'citation stored)))
                          (equal (alist-get 'contextId record) (alist-get 'contextId stored))
                          (string-prefix-p (format "[%s](t3-context://v1/response/%s) REPLY-BODY" (alist-get 'label stored) (alist-get 'contextId stored))
                                           (alist-get 'text reply)))
               (error "The reply lacks its response record: %S" reply))
             (when (t3-shell-test-text source "t3-context://") (error "The reply shows its raw reference"))
             (with-current-buffer source
               (goto-char (point-min))
               (unless (re-search-forward (concat "^T3> ↩ Replying to: " (regexp-quote (substring (alist-get 'text answer) 0 10))
                                                  ".*\nREPLY-BODY why\\?$")
                                          nil t)
                 (error "The reply has no reply card"))
               (goto-char (match-beginning 0))
               (search-forward "Replying to")
               (t3-links-test-show)
               (t3-stock-snap "02-reply-card" :path (t3-shell-test-web-path source) :waitText "REPLY-BODY")
               (t3-links-test-call #'t3-shell-links-open-chip nil)
               (unless (equal (alist-get 'id answer) (alist-get 'id (alist-get 'item (t3-shell-row-at-point))))
                 (error "The reply's reference did not lead back to the response")))
             (princ (format "Reply stored %S with a response record citing message %s; its card's RET went back to it.\n"
                            (alist-get 'text reply) (alist-get 'messageId (alist-get 'citation stored))))))

         ;; paste-thread-reference: into a launched thread and into a new draft; only the send stores it.
         (kill-new source-link)
         (let ((count (length (t3-shell-row-list main))))
           (dolist (buffer (list target (t3-shell-new main project '(:runtime-mode "full-access") t)))
             (with-current-buffer buffer
               (goto-char (point-max))
               (insert "Reply only OK. Reference: ")
               (t3-links-test-call #'t3-shell-links-yank))
             (unless (string-match-p "t3-context://v1/thread/" (t3-links-test-input buffer))
               (error "The paste did not become a thread reference: %S" (t3-links-test-input buffer)))
             (t3-shell-refresh-rows main)
             (accept-process-output nil 0.5)
             (unless (= count (length (t3-shell-row-list main))) (error "Pasting created a thread"))
             (with-current-buffer buffer (goto-char (point-max)) (call-interactively #'t3-shell-return))
             (t3-shell-test-wait "the reference turn" (lambda () (t3-links-test-turn-done-p buffer "Reference:")) 120)
             (let ((stored (t3-links-test-item buffer "user_message" "Reference:")))
               (unless (seq-find (lambda (r) (and (equal "thread" (alist-get 'kind r)) (equal source-id (alist-get 'threadId r))
                                                  (equal (t3-shell-env-id main) (alist-get 'environmentId r))))
                                 (alist-get 'records (alist-get 'context stored)))
                 (error "T3 did not store the pasted reference: %S" stored)))
             (setq count (length (t3-shell-row-list main))))
           (princ "Pasted the copied link as a thread reference into a thread and a new draft; T3 stored it on send only.\n"))

         ;; The sent reference is a chip with the thread's title; RET shows that thread.
         (let ((title (t3-shell-session-title (t3-shell-test-session source))))
           (with-current-buffer target
             (goto-char (point-min))
             (unless (search-forward (concat "Reference: @" title) nil t) (error "The sent reference has no chip"))
             (goto-char (- (point) (length title)))
             (t3-links-test-show)
               (t3-stock-snap "03-thread-chip" :path (t3-shell-test-web-path target) :waitText "Reply only OK.")
             (bury-buffer source)
             (t3-links-test-call #'t3-shell-links-open-chip nil)
             (unless (eq (window-buffer) source) (error "The thread chip did not show its thread")))
           (princ (format "The sent reference reads @%s; RET on it showed the source thread.\n" title)))

         ;; copy-context: the pasted-reference prompt copies with its context and source identity.
         (let ((stored (t3-links-test-item target "user_message" "Reference:")))
           (with-current-buffer target
             (goto-char (point-min))
             (search-forward "Reply only OK. Reference")
             (let ((before (point)))
               (t3-links-test-call #'t3-shell-links-copy-message)
               (let* ((copied (current-kill 0 t))
                      (fragment (t3-links-test-fragment copied))
                      (from (alist-get 'source fragment)))
                 (unless (and (equal (alist-get 'text stored) (substring-no-properties copied))
                              (equal 1 (alist-get 'version fragment))
                              (equal (t3-shell-env-id main) (alist-get 'environmentId from))
                              (equal (t3-shell-session-thread-id (t3-shell-test-session target)) (alist-get 'threadId from))
                              (equal (alist-get 'messageId stored) (alist-get 'messageId from))
                              (equal source-id (alist-get 'threadId (car (alist-get 'records fragment))))
                              (= before (point)))
                   (error "Copy message lost the text, context or source: %S %S" (substring-no-properties copied) fragment))
                 (princ (format "Copied the prompt %S with its thread reference and source message.\n"
                                (substring-no-properties copied))))))))

       ;; prompt-links: copy a prompt link, then open it and a sanitized deep link as unsent drafts.
       (let ((before (length (t3-shell-row-list main)))
             (link (with-current-buffer source
                     (goto-char (point-min))
                     (search-forward "links filler turn 11")
                     (t3-links-test-call #'t3-shell-links-copy-prompt-link nil))))
         (unless (and (equal link (current-kill 0 t)) (string-prefix-p "https://app.t3.codes/new?prompt=" link))
           (error "Copy prompt link gave %S" link))
         (let ((first (t3-links-test-call #'t3-shell-links-open link))
               (second-draft (t3-links-test-call #'t3-shell-links-open "t3code://new?prompt=Review+%E2%80%8Bthis%0D%0Asecond+line")))
           (unless (and (not (eq first second-draft))
                        (equal "links filler turn 11" (t3-links-test-input first))
                        (equal "Review this\nsecond line" (t3-links-test-input second-draft))
                        (null (t3-shell-session-thread-id (t3-shell-test-session first)))
                        (null (t3-shell-session-project-id (t3-shell-test-session second-draft))))
             (error "Prompt links opened %S and %S" (t3-links-test-input first) (t3-links-test-input second-draft)))
           ;; A repository this server lacks: offered without a project, still unsent.
           (let* ((offered nil)
                 (missing (cl-letf (((symbol-function 'y-or-n-p)
                                     (lambda (prompt) (setq offered prompt) t)))
                            (t3-links-test-call #'t3-shell-links-open
                                                "https://app.t3.codes/new?prompt=Review+this+repository&repo=example%2Fprompt-onboarding-fixture"))))
             (unless (and (string-search "example/prompt-onboarding-fixture" (or offered ""))
                          (equal "Review this repository" (t3-links-test-input missing))
                          (null (t3-shell-session-project-id (t3-shell-test-session missing))))
               (error "The missing-repository prompt link opened %S (offered %S, project %S)" (t3-links-test-input missing) offered (t3-shell-session-project-id (t3-shell-test-session missing))))
             (princ (format "A prompt link to a repository the server lacks offered %S and opened %S without a project.\n"
                            offered (t3-links-test-input missing))))
           (t3-shell-refresh-rows main)
           (accept-process-output nil 0.5)
           (unless (= before (length (t3-shell-row-list main))) (error "Opening a prompt link created a thread"))
           (princ (format "Copied %s; it and a t3code:// link opened as unsent drafts (%S, %S).\n"
                          link (t3-links-test-input first) (t3-links-test-input second-draft)))))

       ;; Hosted thread links with a prompt: into the thread's input, never over other unsent text.
       (let ((target (concat source-link "?prompt=Review+%E2%80%8Bnext")))
         (unless (eq source (t3-links-test-call #'t3-shell-links-open target)) (error "The thread link opened another buffer"))
         (unless (equal "Review next" (t3-links-test-input source)) (error "The link's prompt is %S" (t3-links-test-input source)))
         (t3-links-test-clear-input source)
         (with-current-buffer source (goto-char (point-max)) (insert "Keep my draft"))
         (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
           (t3-links-test-call #'t3-shell-links-open target))
         (unless (equal "Keep my draft" (t3-links-test-input source)) (error "The link replaced an unsent prompt"))
         (t3-links-test-clear-input source)
         (princ "A hosted link's prompt went into the thread's input, and did not replace other unsent text.\n"))

       ;; A T3 link in a rendered reply opens in Emacs, not the browser.
       (with-temp-file (getenv "T3_TEST_LINKS_FAKE_SCRIPT")
         (insert (json-serialize `((default . "LINKS-ACK reply.")
                                   (rules . [((match . "links: markdown link")
                                              (text . ,(format "See [the source thread](%s) for details." source-link)))])))))
       (t3-links-test-turn target "links: markdown link")
       (switch-to-buffer target)
       (with-current-buffer target
         (goto-char (point-min))
         ;; Stock shows a thread link as the thread's title, not its label.
         (search-forward (concat "See " (t3-shell-session-title (t3-shell-test-session source)) " for details"))
         (goto-char (+ (match-beginning 0) 4))
         (unless (equal source-link (get-text-property (point) 't3-shell-link)) (error "The reply's link was not rendered as a link"))
         (cl-letf (((symbol-function 'browse-url) (lambda (url &rest _) (error "Opened %s in the browser" url))))
           (t3-shell-test-key target "RET")
           (t3-shell-test-wait "the linked thread" (lambda () (eq (window-buffer) source)) 30)))
       (princ "A hosted thread link in a rendered reply read as the thread's title; RET showed that thread's shell.\n")

       ;; cross-environment-links: from a shell on the second server.
       (let ((other (t3-shell-new second (alist-get 'id (car (t3-shell-projects second))) '(:runtime-mode "full-access") t)))
         (t3-links-test-turn other "hello second")
         (let ((opened (with-current-buffer other
                         (t3-links-test-call #'t3-shell-links-open (concat source-link "?prompt=Cross+server+draft")))))
           (unless (and (eq main (t3-shell-session-env (t3-shell-test-session opened)))
                        (equal source-id (t3-shell-session-thread-id (t3-shell-test-session opened)))
                        (equal "Cross server draft" (t3-links-test-input opened)))
             (error "The link did not open its thread on the first server")))
         (t3-links-test-clear-input source)
         ;; A quote of the first server's paged-out reply, followed from the second server's shell.
         (setq source (t3-links-test-reopen main source))
         (let ((citation (with-current-buffer target
                           (goto-char (point-min)) (search-forward "❝")
                           (get-text-property (point) 't3-shell-links-citation))))
           (with-current-buffer other (t3-links-test-call #'t3-shell-links-open citation))
           (unless (with-current-buffer source (looking-at-p "amber-01"))
             (error "The cross-server quote landed on %S" (t3-links-test-at-point source)))
           ;; A thread reference names its server.
           (let ((shown (with-current-buffer other
                          (t3-links-test-call #'t3-shell-links-open-reference
                                              `((kind . "thread") (environmentId . ,(t3-shell-env-id main)) (threadId . ,source-id))))))
             (unless (and (eq shown source) (eq (window-buffer) source)) (error "The thread reference did not show its thread")))
           (princ "From the second server: a hosted link, a quote and a thread reference opened on the first server.\n")
           ;; With the first server gone, its links fail and nothing changes.
           (t3-shell-disconnect main)
           (t3-shell-test-wait "the disconnect" (lambda () (not (eq 'connected (t3-shell-env-state main)))) 20)
           (switch-to-buffer other)
           (with-current-buffer other
             (let ((link-failure (t3-links-test-failure #'t3-shell-links-open source-link))
                   (quote-failure (t3-links-test-failure #'t3-shell-links-open citation)))
               (unless (and (equal link-failure quote-failure)
                            (string-match-p "not connected.*M-x t3-shell-connections" link-failure))
                 (error "Unexpected failures: %S %S" link-failure quote-failure))
               (unless (eq (window-buffer) other) (error "A failed link changed the shown buffer"))
               (princ (format "With the first server disconnected: %S / %S.\n" link-failure quote-failure)))))))
     (princ "PASS shell-links\n"))))
