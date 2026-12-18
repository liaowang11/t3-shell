;;; shell-links-markdown.el --- Markdown link forms in T3 Shell replies and prompts on stock T3 -*- lexical-binding: t; -*-
;; Ports the user-visible checks of the old markdown-link-forms, file-links and paged-titled-links
;; scenarios: RET on each link form opens the right target (browser, fragment, workspace file at
;; its position, T3 thread in Emacs), and the forms stock leaves plain stay plain.  The browser is
;; stubbed; files open locally (the worktree copy, never the project-root decoy).
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-links)

(defun t3-md-items (buffer)
  (mapcar (lambda (row) (alist-get 'item row))
          (alist-get 'visibleTurnItems (t3-shell-session-projection (t3-shell-test-session buffer)))))

(defun t3-md-item (buffer type needle)
  (seq-find (lambda (item) (and (equal type (alist-get 'type item)) (string-search needle (or (alist-get 'text item) ""))))
            (t3-md-items buffer)))

(defun t3-md-done-p (buffer needle)
  "Non-nil once the prompt containing NEEDLE in BUFFER has a completed reply and the shell is done."
  (let ((tail (seq-drop-while (lambda (item) (not (and (equal "user_message" (alist-get 'type item))
                                                       (string-search needle (or (alist-get 'text item) "")))))
                              (t3-md-items buffer))))
    (and tail (seq-find (lambda (item) (and (equal "assistant_message" (alist-get 'type item))
                                            (equal "completed" (alist-get 'status item))))
                        (cdr tail))
         (eq 'done (t3-shell-test-status buffer)))))

(defun t3-md-turn (buffer text)
  (t3-shell-test-type buffer text)
  (t3-shell-test-wait (format "the turn %S" text) (lambda () (t3-md-done-p buffer text)) 120))

(defun t3-md-goto-link (buffer label)
  "Move point in BUFFER to the first shown LABEL that starts a link; return the destination."
  (with-current-buffer buffer
    (goto-char (point-min))
    (let ((case-fold-search nil) found)
      (while (and (not found) (search-forward label nil t))
        (when (get-text-property (match-beginning 0) 't3-shell-link)
          (setq found (match-beginning 0))))
      (unless found (error "No link labeled %s" label))
      (goto-char found)
      (get-text-property found 't3-shell-link))))

(defun t3-md-plain-p (buffer label)
  "Non-nil when BUFFER shows LABEL and no occurrence carries a link."
  (with-current-buffer buffer
    (goto-char (point-min))
    (let ((case-fold-search nil) (seen nil) (linked nil))
      (while (search-forward label nil t)
        (setq seen t)
        (when (text-property-not-all (match-beginning 0) (match-end 0) 't3-shell-link nil) (setq linked t)))
      (unless seen (error "%s is not shown" label))
      (not linked))))

(defun t3-md-activate (buffer label)
  "Press RET on LABEL's link in BUFFER.
Return (url URL), (jump LINE-TEXT), (file PATH LINE COLUMN TEXT) or (shell BUFFER)."
  (t3-md-goto-link buffer label)
  (let ((before (buffer-list)) (start (with-current-buffer buffer (point))) url)
    (save-window-excursion
      (switch-to-buffer buffer)
      (cl-letf (((symbol-function 'browse-url) (lambda (target &rest _) (setq url target))))
        (t3-shell-test-key buffer "RET"))
      (let ((file (seq-find #'buffer-file-name (seq-difference (buffer-list) before)))
            (shell (seq-find (lambda (b) (and (memq b (t3-shell-buffers)) (not (eq b buffer))))
                             (list (window-buffer)))))
        (cond
         (url (list 'url url))
         (file (with-current-buffer file
                 (prog1 (list 'file (buffer-file-name) (line-number-at-pos) (current-column) (buffer-string))
                   (kill-buffer))))
         (shell (list 'shell shell))
         ((/= start (with-current-buffer buffer (point)))
          (with-current-buffer buffer
            (list 'jump (buffer-substring-no-properties (point) (line-end-position)))))
         (t (error "RET on %s did nothing" label)))))))

(defun t3-md-titled-reply (target environment)
  "The scripted Markdown reply of the old paged-titled-links scenario."
  (let ((file "titled%20link%20fixture.txt"))
    (mapconcat
     #'identity
     (list
      "Saved Markdown link fixtures:"
      ""
      (format "- [Open quoted fixture](%s:2:4 \"Quoted title\")" file)
      (format "- [Open apostrophe fixture](%s:2:4 'Apostrophe title')" file)
      (format "- [Open parentheses fixture](%s:2:4 (Paren title))" file)
      (format "- [escaped \\[id\\] filename](%s:2:4)" file)
      (format "- [escaped backslash\\\\](%s:2:4)" file)
      "- [Unbalanced destination](file(test.txt:2:4"
      "- [Open escaped path](file\\(test\\).txt:2:4)"
      "- [Open nested path](file(foo(bar)).txt:2:4)"
      (format "- [Open suffix range](%s:2-3)" file)
      (format "- [Open fragment range](%s#L2-L3)" file)
      "- [Blocked browser scheme](javascript:alert(1))"
      (format "- `[Not a link here](%s:2:4)` stays code." file)
      (format "- ![Image label opens its file](%s)" file)
      ""
      "Web links: [Open HTTPS fixture](https://example.org/docs/page?q=one%20two#part) and"
      "[Open HTTP fixture](http://example.org/a(b)c)."
      "Autolinks: <https://example.org/angle?q=one%20two#section>, \\<https://example.org/angle-escaped>,"
      "and `<https://example.org/angle-code>`."
      "Bare: visit https://example.org/bare/path?q=one%20two#part. Also (see http://example.org/bare/a(b)c(d))."
      "Code `https://example.org/bare-code` and xhttps://example.org/not-a-token stay plain."
      ""
      (format "Thread links: [Open custom T3 thread](t3-thread://v1/%s) and" target)
      (format "[Open hosted T3 thread](https://app.t3.codes/threads/%s/%s)." environment target)
      (format "Unlabeled: <t3-thread://v1/%s> and <t3-thread://v2/%s/%s>." target environment target)
      "Literal: \\<t3-thread://v1/literal-example> and `<t3-thread://v2/literal/example>`."
      ""
      "````text"
      (format "[Literal in long fence](%s:2:4)" file)
      "```"
      (format "[Literal after short fence](%s:2:4)" file)
      "https://example.org/bare-fenced"
      "````"
      ""
      (format "[Open after fenced examples](%s:2:4)" file)
      ""
      "~~~"
      (format "[Literal in tilde fence](%s:2:4)" file)
      "~~~ not a close"
      (format "[Literal after false close](%s:2:4)" file)
      "~~~"
      ""
      (format "Inline ``[Literal in double ticks](%s:2:4) ` inside`` and ```[Literal in triple ticks](%s:2:4) `` inside``` then [Open after inline examples](%s:2:4)." file file file)
      (format "Unmatched ` backtick, then [Open with unmatched backticks](%s:2:4)." file)
      ""
      "```"
      (format "[Literal in open fence](%s:2:4)" file))
     "\n")))

(defun t3-md-show (buffer)
  (switch-to-buffer buffer)
  (set-window-point (selected-window) (with-current-buffer buffer (point)))
  (recenter))

(t3-shell-test-run
 (lambda ()
   (let* ((browse-url-browser-function (lambda (url &rest _) (error "Opened %s in the browser" url)))
          (env (t3-shell-test-connect))
          (root (file-truename (getenv "T3_TEST_LINKS_ROOT")))
          (project (t3-shell-test-project env root))
          (forms (t3-shell-new env project '(:runtime-mode "full-access") t)))
     ;; markdown-link-forms
     (t3-md-turn forms "link-forms: reply")
     (pcase-dolist (`(,label . ,want)
                    `(("the docs" url "https://example.com/docs")
                      ("www.example.com/start" url "http://www.example.com/start")
                      ("me@example.com" url "mailto:me@example.com")
                      ("[1]" jump "[1]: The note.")
                      ("jump" jump "Setup")
                      ("x.txt · L2" file ,(expand-file-name "src/x.txt" root) 2 0)
                      ("vs" file ,(expand-file-name "notes.md" root) 3 0)
                      ("raw anchor" url "https://example.org/raw")
                      ("http://localhost:18780" url "http://localhost:18780")))
       (let ((got (t3-md-activate forms label)))
         (when (eq (car got) 'file) (setcar (cdr got) (file-truename (cadr got))) (setq got (butlast got)))
         (unless (equal got want) (error "%s gave %S, want %S" label got want))
         (princ (format "%s -> %S\n" label got))))
     (unless (and (t3-md-plain-p forms "zed") (t3-md-plain-p forms "，然后刷新") (not (t3-shell-test-text forms "[ref]:")))
       (error "zed://, the CJK tail or the definition is wrong"))
     (princ "zed:// stayed plain, the bare URL ended at the fullwidth comma, the definition rendered as nothing.\n")
     ;; file-links
     (t3-md-turn forms "file-links: reply")
     (pcase-dolist (`(,label ,file ,line) `(("x.txt · L2" "src/x.txt" 2) ("notes.md · L3" "notes.md" 3)))
       (pcase-let ((`(,kind ,path ,at ,_column ,text) (t3-md-activate forms label)))
         (unless (and (eq kind 'file) (equal (file-truename path) (expand-file-name file root)) (= at line)
                      (string-search "target" (nth (1- line) (split-string text "\n"))))
           (error "%s opened %S line %S" label path at))))
     (with-current-buffer forms
       (goto-char (point-min)) (search-forward "END-LINKS"))
     (unless (and (t3-md-plain-p forms "origin/main") (t3-md-plain-p forms "/api/users.json")
                  (with-current-buffer forms
                    (goto-char (point-min)) (search-forward "END-FILES")
                    (search-backward (concat root "/notes.md\n"))
                    (not (get-text-property (point) 't3-shell-link))))
       (error "A route, branch or fenced path became a link"))
     (princ "Inline src/x.txt:2 and prose <root>/notes.md:3 (shown as x.txt · L2, notes.md · L3) opened their lines; origin/main, /api/users.json and the fenced path stayed plain.\n")
     (with-current-buffer forms (goto-char (point-min)) (search-forward "LINK-FORMS") (t3-md-show forms))
     (t3-stock-snap "01-link-forms" :path (t3-shell-test-web-path forms) :waitText "END-FILES")

     ;; paged-titled-links: a worktree thread, the reply and a prompt pushed out of the first window.
     (let* ((target-buffer (t3-shell-new env project '(:runtime-mode "full-access") t))
            (titled (t3-shell-new env project '(:runtime-mode "full-access"
                                                 :workspace-strategy ((type . "worktree") (baseRef . "main") (startFromOrigin . :false)))
                                  t))
            target worktree thread user-message reply-message)
       (t3-md-turn target-buffer "Titled link target")
       (setq target (t3-shell-session-thread-id (t3-shell-test-session target-buffer)))
       (t3-md-turn titled "paged-titled-links: first turn")
       (setq thread (t3-shell-session-thread-id (t3-shell-test-session titled))
             worktree (alist-get 'worktreePath (t3-shell-session-thread (t3-shell-test-session titled))))
       (unless (and worktree (file-directory-p worktree)) (error "The titled thread has no worktree"))
       (dolist (name '("titled link fixture.txt" "file(test).txt" "file(foo(bar)).txt" "mention fixture.txt"))
         (write-region "first line\nTitled link fixture bytes\n" nil (expand-file-name name worktree) nil 'silent))
       (write-region "first line\nProject root copy\n" nil (expand-file-name "titled link fixture.txt" root) nil 'silent)
       (with-temp-file (getenv "T3_TEST_FAKE_ANTHROPIC_SCRIPT")
         (insert (json-serialize `((default . "MD-ACK reply.")
                                   (rules . [((match . "paged-titled-links: show the links")
                                              (text . ,(t3-md-titled-reply target (t3-shell-env-id env))))])))))
       (t3-shell-session-call (t3-shell-test-session titled) "send"
                              `((text . "paged-titled-links: prompt with [Open user file fixture](titled%20link%20fixture.txt:2) and `https://example.org/user-literal`.")
                                (mentions . ["mention fixture.txt"]) (mentionWorkspace . ,worktree))
                              (lambda (_r failure) (when failure (error "send: %s" failure))))
       (t3-shell-test-wait "the prompt turn" (lambda () (t3-md-done-p titled "paged-titled-links: prompt with")) 120)
       (t3-md-turn titled "paged-titled-links: show the links")
       (setq user-message (alist-get 'messageId (t3-md-item titled "user_message" "Open user file fixture"))
             reply-message (alist-get 'messageId (t3-md-item titled "assistant_message" "Open quoted fixture")))
       (with-current-buffer titled (goto-char (point-min)) (search-forward "Web links:") (t3-md-show titled)
                                  (recenter 0)) ; the thread links and fences, as the web shot shows them
       (t3-stock-snap "02-titled-links" :path (t3-shell-test-web-path titled) :waitText "Open with unmatched backticks")
       (dotimes (i 11) (t3-md-turn titled (format "paged-titled-links: filler %02d" (1+ i))))
       (kill-buffer titled)
       (setq titled (t3-shell-open-thread env thread t))
       (t3-shell-test-wait "the reopened thread" (lambda () (t3-shell-test-text titled "filler 11")) 60)
       (when (or (t3-shell-test-text titled "Open quoted fixture") (t3-shell-test-text titled "Open user file fixture"))
         (error "The titled links were in the first history window"))
       (let (done failure)
         (t3-shell-links-goto-message titled reply-message (lambda (_p f) (setq done t failure f)))
         (t3-shell-test-wait "paging the reply in" (lambda () done) 60)
         (when failure (error "%s" failure)))
       (let ((want (file-truename (expand-file-name "titled link fixture.txt" worktree))))
         (pcase-dolist (`(,label ,name ,column)
                        '(("Open quoted fixture" "titled link fixture.txt" 3) ("Open apostrophe fixture" "titled link fixture.txt" 3)
                          ("Open parentheses fixture" "titled link fixture.txt" 3) ("escaped [id] filename" "titled link fixture.txt" 3)
                          ("escaped backslash\\" "titled link fixture.txt" 3) ("Open escaped path" "file(test).txt" 3)
                          ("Open nested path" "file(foo(bar)).txt" 3) ("Open suffix range" "titled link fixture.txt" 0)
                          ("Open fragment range" "titled link fixture.txt" 0) ("Open after fenced examples" "titled link fixture.txt" 3)
                          ("Open after inline examples" "titled link fixture.txt" 3) ("Open with unmatched backticks" "titled link fixture.txt" 3)))
           (pcase-let ((`(,kind ,path ,line ,col ,text) (t3-md-activate titled label)))
             (unless (and (eq kind 'file) (equal (file-truename path) (file-truename (expand-file-name name worktree)))
                          (= line 2) (= col column) (equal text "first line\nTitled link fixture bytes\n"))
               (error "%s opened %S at %S:%S" label path line col))))
         (princ (format "Twelve titled, escaped, range and fenced-neighbour file links opened the worktree copy (%s) at line 2.\n"
                        (file-name-nondirectory want))))
       (pcase-dolist (`(,label . ,url)
                      '(("Open HTTPS fixture" . "https://example.org/docs/page?q=one%20two#part")
                        ("Open HTTP fixture" . "http://example.org/a(b)c")
                        ("https://example.org/angle?q=one%20two#section" . "https://example.org/angle?q=one%20two#section")
                        ;; An escaped `<' is a plain `<'; stock still links the URL after it.
                        ("https://example.org/angle-escaped" . "https://example.org/angle-escaped")
                        ("https://example.org/bare/path?q=one%20two#part" . "https://example.org/bare/path?q=one%20two#part")
                        ("http://example.org/bare/a(b)c(d)" . "http://example.org/bare/a(b)c(d)")))
         (let ((got (t3-md-activate titled label)))
           (unless (equal got (list 'url url)) (error "%s gave %S" label got))))
       (dolist (label '("Blocked browser scheme" "Unbalanced destination" "Not a link here"
                        "Literal in long fence" "Literal after short fence" "Literal in tilde fence"
                        "Literal after false close" "Literal in open fence" "Literal in double ticks" "Literal in triple ticks"
                        "https://example.org/angle-code" "https://example.org/bare-code"
                        "https://example.org/bare-fenced" "https://example.org/not-a-token"
                        "t3-thread://v1/literal-example" "t3-thread://v2/literal/example"))
         (unless (t3-md-plain-p titled label) (error "%s became a link" label)))
       ;; An image label is the link that stays when the image cannot be drawn (a tty).
       (when (t3-md-plain-p titled "Image label opens its file") (error "The image label is not a link"))
       (unless (t3-shell-test-text titled "Literal: <t3-thread://v1/literal-example>") (error "The escaped literal kept its backslash"))
       (princ "Six web links went to the browser stub with their exact URLs; sixteen literal forms stayed plain; an image label opens its file.\n")
       ;; Stock shows every thread link as the target's title, whatever its label.
       (let ((wanted (list (concat "t3-thread://v1/" target)
                           (format "https://app.t3.codes/threads/%s/%s" (t3-shell-env-id env) target)
                           (concat "t3-thread://v1/" target)
                           (format "t3-thread://v2/%s/%s" (t3-shell-env-id env) target)))
             (found nil))
         (with-current-buffer titled
           (goto-char (point-min))
           (search-forward "Thread links:")
           (while (and (< (length found) 4) (search-forward "Titled link target" nil t))
             (when (get-text-property (match-beginning 0) 't3-shell-link)
               (push (cons (match-beginning 0) (get-text-property (match-beginning 0) 't3-shell-link)) found))))
         (setq found (nreverse found))
         (unless (equal (mapcar #'cdr found) wanted) (error "The thread links read %S" found))
         (dolist (link found)
           (with-current-buffer titled (goto-char (car link)))
           (save-window-excursion
             (switch-to-buffer titled)
             (goto-char (car link))
             (t3-shell-test-key titled "RET")
             (t3-shell-test-wait (format "%s to show the target" (cdr link)) (lambda () (eq (window-buffer) target-buffer)) 30))))
       (princ "Thread links (t3-thread v1, hosted, v1 and v2 autolinks) read as the target's title and showed its shell in Emacs.\n")
       ;; The saved prompt: its Markdown file link and its mention chip open the worktree files.
       (let (done)
         (t3-shell-links-goto-message titled user-message (lambda (_p _f) (setq done t)))
         (t3-shell-test-wait "paging the prompt in" (lambda () done) 60))
       (pcase-dolist (`(,label ,name ,line) '(("Open user file fixture" "titled link fixture.txt" 2)
                                              ("@mention fixture.txt" "mention fixture.txt" 1)))
         (pcase-let ((`(,kind ,path ,at) (t3-md-activate titled label)))
           (unless (and (eq kind 'file) (equal (file-truename path) (file-truename (expand-file-name name worktree))) (= at line))
             (error "%s opened %S line %S" label path at))))
       (unless (t3-md-plain-p titled "https://example.org/user-literal") (error "The prompt's code URL became a link"))
       (princ "The paged prompt's file link and mention chip opened the worktree files; its code URL stayed plain.\n"))
     (princ "PASS shell-links-markdown\n"))))
