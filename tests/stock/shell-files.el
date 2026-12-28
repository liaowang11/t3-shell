;;; shell-files.el --- T3 Shell finds, searches, edits and downloads a server's files -*- lexical-binding: t; -*-
;; The local server counts as another host here, with no path for Emacs to its checkouts.
(eval-and-compile (load (expand-file-name "shell-lib" (file-name-directory (macroexp-file-name))) nil t))
(require 't3-shell-files)

(advice-add 't3-shell-env-local-p :override #'ignore)

(defun t3-files-stock--disk (root path)
  "The text of PATH under ROOT, read from the disk."
  (with-temp-buffer (insert-file-contents (expand-file-name path root)) (buffer-string)))

(t3-shell-test-run
 (lambda ()
   (let* ((env (t3-shell-test-connect)) (root (getenv "T3_TEST_FILES_APP"))
          (shell (t3-shell-new env (t3-shell-test-project env root) nil t)) seen file)
     ;; A folder first, then a file in it, as the minibuffer would ask twice.
     (cl-letf (((symbol-function 'completing-read)
                (let ((typed '("deep" "src/deep/")))
                  (lambda (_ table &rest _)
                    (let ((found (all-completions (pop typed) table)))
                      (push found seen)
                      (if (= 1 (length seen)) (seq-find (lambda (path) (string-suffix-p "deep/" path)) found)
                        (seq-find (lambda (path) (string-suffix-p ".txt" path)) found)))))))
       (with-current-buffer shell (call-interactively #'t3-shell-find-file)))
     (t3-shell-test-wait "the file" (lambda () (setq file (t3-shell-file--find-buffer (t3-shell-env-id env) (t3-shell-env-url env) root "src/deep/notes.txt"))))
     (unless (string-search "Needle two" (with-current-buffer file (buffer-string))) (error "Not its text"))
     (princ "A file was found through its folder and opened.\n")

     (with-current-buffer file
       (t3-shell-remote-file-edit)
       (goto-char (point-max)) (insert "four\n") (save-buffer))
     (t3-shell-test-wait "the save" (lambda () (not (buffer-modified-p file))))
     (unless (equal "one\nNeedle two\nthree\nfour\n" (t3-files-stock--disk root "src/deep/notes.txt")) (error "Not on the disk"))
     (princ "An edit was saved on the server.\n")

     (write-region "changed there\n" nil (expand-file-name "src/deep/notes.txt" root) nil 'silent)
     (let (asked)
       (cl-letf (((symbol-function 'completing-read) (lambda (prompt &rest _) (setq asked prompt) "Decide later")))
         (with-current-buffer file (insert "five\n") (save-buffer))
         (t3-shell-test-wait "the question" (lambda () asked)))
       (unless (and (string-search "changed on" asked) (buffer-modified-p file)
                    (equal "changed there\n" (t3-files-stock--disk root "src/deep/notes.txt")))
         (error "Asked %S" asked))
       (setq asked nil)
       (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) (setq asked t) "Save my text over it")))
         (with-current-buffer file (save-buffer))
         (t3-shell-test-wait "the second save" (lambda () (not (buffer-modified-p file)))))
       (unless (string-suffix-p "five\n" (t3-files-stock--disk root "src/deep/notes.txt")) (error "Not replaced")))
     (princ "A change on the server was not written over without a question.\n")

     (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "needle")))
       (with-current-buffer shell (call-interactively #'t3-shell-search-files)))
     (let ((results (window-buffer)))
       (t3-shell-test-wait "matches" (lambda () (t3-shell-test-text results "src/code.txt:1:")))
       (unless (t3-shell-test-text results "src/deep/notes.txt:2:") (error "Case mattered: %s" (with-current-buffer results (buffer-string))))
       (with-current-buffer results (goto-char (point-min)))
       (next-error) (next-error)
       (t3-shell-test-wait "the match's file" (lambda () (with-current-buffer (window-buffer) (and t3-shell-file--remote-context (looking-at-p "[Nn]eedle"))))))
     (princ "A search listed its matches and next-error went to them.\n")

     (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Say this better")))
       (with-current-buffer file
         (goto-char (point-min)) (forward-line 1)
         (call-interactively #'t3-shell-remote-file-comment)))
     (unless (with-current-buffer shell (string-search "@src/deep/notes.txt:L2" (t3-shell-prompt-text))) (error "No comment in the draft"))
     (princ "A comment on a line went to the draft.\n")

     (let ((target (expand-file-name "copy.txt" (file-name-directory root))))
       (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) target)))
         (with-current-buffer file (call-interactively #'t3-shell-remote-file-download)))
       (t3-shell-test-wait "the download" (lambda () (file-exists-p target)))
       (unless (equal (t3-files-stock--disk root "src/deep/notes.txt") (t3-files-stock--disk root target)) (error "Another text")))
     (princ "The file was downloaded.\nPASS shell-files\n"))))
