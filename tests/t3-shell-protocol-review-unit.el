;;; t3-shell-protocol-review-unit.el --- Rewind recovery regressions -*- lexical-binding: t; -*-

(require 'ert)
(require 't3-shell)
(require 't3-shell-lifecycle)
(require 't3-shell-links)

(ert-deftest t3-shell-protocol-rewind-recalls-file-and-response-into-send-params ()
  (let* ((mention '((kind . "mention") (contextId . "file-1") (path . "src/源.ts")))
         (response '((kind . "response") (contextId . "reply-1") (itemId . "answer")))
         (text (t3-shell-lifecycle-recalled-text
                "Explain [source](t3-context://v1/mention/file-1) and [earlier](t3-context://v1/response/reply-1)"
                (list mention response) "/widget")))
    (with-temp-buffer
      (setq-local t3-shell--input-start (point-min-marker))
      (insert text)
      (let ((params (t3-shell-compose-params (list :string text :mentions (t3-shell-compose-mentions)))))
        (should (string-prefix-p "Explain @src/源.ts and " (buffer-string)))
        (should (equal ["src/源.ts"] (alist-get 'mentions params)))
        (should (equal "/widget" (alist-get 'mentionWorkspace params)))
        (should (equal "answer" (alist-get 'itemId (aref (alist-get 'threadReferences params) 0))))
        (should (= 1 (length (alist-get 'threadReferences params))))))))

(ert-deftest t3-shell-protocol-rewind-draft-precedes-single-commit ()
  (with-temp-buffer
    (let ((session (t3-shell-make-session (t3-shell-env--make :url "fixture") "th"))
          calls prepare finish)
      (setf (t3-shell-session-buffer session) (current-buffer))
      (setq-local t3-shell--session session)
      (setq-local t3-shell--input-start (point-min-marker))
      (cl-letf (((symbol-function 't3-shell-compose--temp-dir-for) (lambda (&rest _) "/fixture"))
                ((symbol-function 't3-shell-rerender) #'ignore)
                ((symbol-function 't3-shell-session-call)
                 (lambda (_s method params cb)
                   (push method calls)
                   (pcase method
                     ("rewind-prepare" (setq prepare cb))
                     ("rewind-commit"
                      (should (equal "typed while preparing\n\nrecalled" (buffer-string)))
                      (should (equal "once" (alist-get 'nonce params)))
                      (should (>= t3-shell-request-timeout 150))
                      (setq finish cb))))))
        (t3-shell-lifecycle--rewind session nil nil nil)
        (insert "typed while preparing")
        (funcall prepare '((nonce . "once") (text . "recalled")) nil)
        ;; Losing the reply must not replace the prompt, discard it, or trigger a replay.
        (insert " again")
        (should-error (t3-shell-send-input) :type 'user-error)
        (should-error (t3-shell-queue-input) :type 'user-error)
        (should-error (t3-shell-queue-action "start" "r") :type 'user-error)
        (should t3-shell-lifecycle--rewind-pending)
        (funcall finish nil "No acknowledgement")
        (should-not t3-shell-lifecycle--rewind-pending)
        (should (equal '("rewind-commit" "rewind-prepare") calls))
        (should (equal "typed while preparing\n\nrecalled again" (buffer-string)))))))

(ert-deftest t3-shell-protocol-rewind-older-helper-refuses-before-mutation ()
  (with-temp-buffer
    (let ((session (t3-shell-make-session (t3-shell-env--make :url "fixture") "th")) calls)
      (setf (t3-shell-session-buffer session) (current-buffer))
      (setq-local t3-shell--session session)
      (cl-letf (((symbol-function 't3-shell-compose--temp-dir-for) (lambda (&rest _) "/fixture"))
                ((symbol-function 't3-shell-session-call)
                 (lambda (_s method _p cb) (push method calls) (funcall cb nil "Unknown helper method."))))
        (t3-shell-lifecycle--rewind session nil nil t)
        (should (equal '("rewind-prepare") calls))
        (should (equal "" (buffer-string)))))))
(ert-deftest t3-shell-protocol-rewind-abandons-own-nonce-if-composer-busy ()
  (with-temp-buffer
    (let ((session (t3-shell-make-session (t3-shell-env--make :url "fixture") "th")) prepare calls)
      (setf (t3-shell-session-buffer session) (current-buffer))
      (cl-letf (((symbol-function 't3-shell-compose--temp-dir-for) (lambda (&rest _) "/fixture"))
                ((symbol-function 't3-shell-session-call)
                 (lambda (_s method params cb)
                   (push (cons method (alist-get 'nonce params)) calls)
                   (when (equal method "rewind-prepare") (setq prepare cb)))))
        (t3-shell-lifecycle--rewind session nil nil nil)
        (setq-local t3-shell-compose--editing t)
        (should-error (funcall prepare '((nonce . "owned")) nil) :type 'user-error)
        (should (equal calls '(("rewind-cancel" . "owned") ("rewind-prepare"))))))))

;;; t3-shell-protocol-review-unit.el ends here
