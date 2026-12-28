;;; t3-shell-markdown.el --- Render agent Markdown for T3 Shell -*- lexical-binding: t; -*-

;; This file is not part of GNU Emacs.

;;; Commentary:

;; `t3-shell-markdown-render' turns Markdown text into a propertized string:
;; markup characters are hidden, emphasis and headings get faces, fenced code is
;; fontified with the language's major mode, tables are drawn with box-drawing
;; characters, and links become buttons.  It renders streaming text too: an
;; unclosed fence runs to the end, an unfinished table row waits for its line end.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'seq)

(defgroup t3-shell-markdown nil
  "Markdown rendering in T3 Shell."
  :group 't3-shell)

(defface t3-shell-markdown-h1 '((t :inherit (bold font-lock-function-name-face) :height 1.25))
  "Level-one headings.")
(defface t3-shell-markdown-h2 '((t :inherit (bold font-lock-function-name-face) :height 1.12))
  "Level-two headings.")
(defface t3-shell-markdown-h3 '((t :inherit (bold font-lock-function-name-face)))
  "Headings below level two.")
(defface t3-shell-markdown-code '((t :inherit (fixed-pitch font-lock-constant-face)))
  "Inline code.")
(defface t3-shell-markdown-code-block '((((background light)) :extend t :background "#f4f4f2")
                                        (((background dark)) :extend t :background "#26282c")
                                        (t :extend t))
  "Background of fenced code blocks.")
(defface t3-shell-markdown-code-language '((t :inherit (shadow italic)))
  "The language label above a fenced code block.")
(defface t3-shell-markdown-quote '((t :inherit (italic font-lock-doc-face)))
  "Block quotes.")
(defface t3-shell-markdown-table-border '((t :inherit shadow))
  "Table borders.")
(defface t3-shell-markdown-table-header '((t :inherit bold))
  "Table header cells.")
(defface t3-shell-markdown-bullet '((t :inherit font-lock-keyword-face))
  "List bullets and numbers.")
(defface t3-shell-markdown-rule '((t :inherit shadow))
  "Horizontal rules.")
(defface t3-shell-markdown-link '((t :inherit link))
  "Links.")

(defcustom t3-shell-markdown-languages
  '(("sh" . sh-mode) ("bash" . sh-mode) ("shell" . sh-mode) ("zsh" . sh-mode) ("console" . sh-mode)
    ("elisp" . emacs-lisp-mode) ("emacs-lisp" . emacs-lisp-mode) ("lisp" . lisp-mode)
    ("js" . js-mode) ("javascript" . js-mode) ("jsx" . js-mode) ("json" . js-json-mode)
    ("ts" . typescript-ts-mode) ("typescript" . typescript-ts-mode) ("tsx" . tsx-ts-mode)
    ("py" . python-mode) ("python" . python-mode) ("rb" . ruby-mode) ("ruby" . ruby-mode)
    ("c" . c-mode) ("cpp" . c++-mode) ("c++" . c++-mode) ("java" . java-mode)
    ("go" . go-ts-mode) ("rust" . rust-ts-mode) ("rs" . rust-ts-mode)
    ("yaml" . yaml-ts-mode) ("yml" . yaml-ts-mode) ("toml" . conf-toml-mode)
    ("html" . html-mode) ("xml" . nxml-mode) ("css" . css-mode) ("sql" . sql-mode)
    ("diff" . diff-mode) ("patch" . diff-mode) ("nix" . nix-mode) ("md" . markdown-mode)
    ("markdown" . markdown-mode))
  "Fence language names mapped to major modes used to fontify code.
Unlisted names render as plain code, so text cannot invoke arbitrary modes."
  :type '(alist :key-type string :value-type function))

(defcustom t3-shell-markdown-fontify-limit 20000
  "Code blocks longer than this many characters are not fontified."
  :type 'integer)

(defvar t3-shell-markdown-link-function nil
  "Function called with (DESTINATION) to follow a rendered link.
Buffers set it locally; nil means `browse-url' for URLs and `find-file' for
paths.")

(defvar-keymap t3-shell-markdown-link-map
  :doc "Keymap on rendered links."
  "RET" #'t3-shell-markdown-follow-link
  "<mouse-1>" #'t3-shell-markdown-follow-link
  "<mouse-2>" #'t3-shell-markdown-follow-link)

;;;; Inline

;; Which spans become links follows stock v0.1.11 (packages/shared/src/markdownLinks.ts,
;; micromark-extension-gfm-autolink-literal, codexFileCitations.ts).

(defvar t3-shell-markdown--definitions nil
  "Reference link definitions of the document being rendered.
An alist of folded label to destination.")
(defvar t3-shell-markdown--footnotes nil
  "Folded labels of the footnotes defined in the document being rendered.")
(defvar t3-shell-markdown-link-label-function nil
  "Function of (DESTINATION LABEL) giving the label a link shows.
It returns nil to keep LABEL. `t3-shell-links' shows a T3 thread link with the
thread's title, as stock does.")

(defvar t3-shell-markdown--raw-html nil
  "Non-nil while rendering text whose `<a href>' labels stock links.
That is assistant text.")

;; `t3-shell-markdown-preview' draws this rendering over the text being typed.
(defvar t3-shell-markdown--constructs 'unused
  "Bind to nil to collect the constructs `t3-shell-markdown-inline' renders.
Its text then carries `t3-shell-markdown-source', the position of each
character in a buffer.  The value becomes a list of (START . END), such as
the two ends of a bold span with its markers.  What it would draw as other
text (images, entities, short file names) then stays as typed.")

(defun t3-shell-markdown--construct (first &optional last)
  "Collect the construct from the start of string FIRST to the end of LAST.
LAST defaults to FIRST."
  (let ((last (or last first)))
    (push (cons (get-text-property 0 't3-shell-markdown-source first)
                (1+ (get-text-property (1- (length last)) 't3-shell-markdown-source last)))
          t3-shell-markdown--constructs)))

(defconst t3-shell-markdown--inline-regexp
  (rx (or (group-n 1 (+ "`"))                                   ; code span opener
          (group-n 2 (? "!") "[")                               ; link, image, reference or footnote
          (group-n 3 "<" (any "A-Za-z") (repeat 1 31 (any "A-Za-z0-9+.-")) ":"
                   (* (not (any "<>" space cntrl))) ">")        ; autolink
          (group-n 4 "<" (+ (any "A-Za-z0-9.!#$%&'*+/=?^_`{|}~-")) "@"
                   (any "A-Za-z0-9") (* (any "A-Za-z0-9.-")) ">") ; email autolink
          (group-n 9 "<" (any "aA") (any " \t") (* (not (any "<>\n"))) ">") ; raw anchor
          (group-n 5 "http" (? "s") "://" (+ (not (any space cntrl "<>`\""))))
          (group-n 6 "www." (+ (not (any space cntrl "<>`\""))))
          (seq ":codex-file-citation"
               (group-n 8 (? "[" (* (not (any "]\n"))) "]") "{" (* (not (any "}\n"))) "}"))
          (group-n 10 (or "**" "__"))
          (group-n 11 "~~")
          (group-n 12 (any "*_"))
          (group-n 13 "\\" (any punct))
          (group-n 14 "&" (or (seq "#" (+ (any "0-9A-Fa-fxX"))) (seq (any "A-Za-z") (* (any "A-Za-z0-9")))) ";")
          (group-n 15 "\\\n")                                    ; hard line break
          (group-n 16 "<" (or (seq (any "bB") (any "rR") (* blank) (? "/"))
                              (seq (+ (any "A-Za-z")) (? blank (* (not (any "<>\n")))))) ">")))) ; formatting tag

(defconst t3-shell-markdown--html-faces
  '(("b" . bold) ("strong" . bold) ("i" . italic) ("em" . italic) ("u" . underline) ("ins" . underline)
    ("s" . (:strike-through t)) ("del" . (:strike-through t))
    ("code" . t3-shell-markdown-code) ("kbd" . t3-shell-markdown-code) ("samp" . t3-shell-markdown-code)
    ("sub") ("sup") ("small") ("mark") ("span"))
  "Inline HTML elements shown as formatting, with their faces.")

(defun t3-shell-markdown--link-props (destination)
  (list 'face 't3-shell-markdown-link 'mouse-face 'highlight 'keymap t3-shell-markdown-link-map
        'follow-link t 't3-shell-link destination 'help-echo destination))

(defun t3-shell-markdown--code-end (text start &optional unclosed)
  "Return the end of a code span at START in TEXT, or nil if unclosed.
UNCLOSED is a list whose cdr collects the backtick counts found to have no
closer, so scanning TEXT from left to right looks for each only once."
  (save-match-data
    (let* ((first (string-match "`+" text start))
           (end (match-end 0))
           (width (- end first)))
      (unless (memq width (cdr unclosed))
        (catch 'found
          (while (string-match "`+" text end)
            (setq end (match-end 0))
            (when (= (- end (match-beginning 0)) width)
              (throw 'found end)))
          (when unclosed (push width (cdr unclosed)))
          nil)))))

(defun t3-shell-markdown--brackets (text unclosed)
  "Map the index after each `[' in TEXT to the index of its matching `]'.
A blank line ends an open bracket.  UNCLOSED is as for
`t3-shell-markdown--code-end'."
  (let ((matches (make-hash-table)) (open nil) (i 0) (n (length text)))
    (while (< i n)
      (pcase (aref text i)
        (?\\ (cl-incf i))
        (?` (setq i (1- (or (t3-shell-markdown--code-end text i unclosed)
                            (progn (string-match "`+" text i) (match-end 0))))))
        (?\[ (push (1+ i) open))
        (?\] (when open (puthash (pop open) i matches)))
        (?\n (when (and (< (1+ i) n) (eq (aref text (1+ i)) ?\n)) (setq open nil))))
      (cl-incf i))
    matches))

(defun t3-shell-markdown--link-destination (text start)
  "Parse `(DEST \"title\")' at START in TEXT; return (DEST . END) or nil.
DEST may be in angle brackets, or bare with balanced or escaped parentheses."
  (when (and (< start (length text)) (eq (aref text start) ?\())
    (let ((i (1+ start)) (n (length text)) dest)
      (while (and (< i n) (memq (aref text i) '(?\s ?\t))) (cl-incf i))
      (if (and (< i n) (eq (aref text i) ?<))
          (let ((close (string-search ">" text i)))
            (when (and close (not (string-search "\n" (substring text i close))))
              (setq dest (substring text (1+ i) close) i (1+ close))))
        (let ((from i) (depth 0) (done nil))
          (while (and (not done) (< i n))
            (pcase (aref text i)
              (?\\ (cl-incf i (if (and (< (1+ i) n) (memq (aref text (1+ i)) '(?\\ ?\( ?\)))) 2 1)))
              (?\( (if (> (cl-incf depth) 32) (setq done 'bad) (cl-incf i)))
              (?\) (if (zerop depth) (setq done t) (cl-decf depth) (cl-incf i)))
              ((or ?\s ?\t ?\n) (setq done (if (zerop depth) t 'bad)))
              (_ (cl-incf i))))
          (when (and (eq done t) (> i from)) (setq dest (substring text from i)))))
      (when dest
        (when (string-match (rx bos (? (+ blank)
                                       (or (seq "\"" (* (or (seq "\\" nonl) (not (any "\"\\\n")))) "\"")
                                           (seq "'" (* (or (seq "\\" nonl) (not (any "'\\\n")))) "'")
                                           (seq "(" (* (or (seq "\\" nonl) (not (any "()\\\n")))) ")")))
                                (* blank) ")")
                            (substring-no-properties text i))
          (cons (t3-shell-markdown--decode-entities
                 (replace-regexp-in-string (rx "\\" (group (any "()\\"))) "\\1" dest))
                (+ i (match-end 0))))))))

(defun t3-shell-markdown--label-key (label)
  "Fold reference LABEL the way CommonMark matches it."
  (downcase (replace-regexp-in-string "[ \t\n]+" " " (string-trim label))))

(defun t3-shell-markdown--unicode-punctuation-p (char)
  "Non-nil when CHAR is Unicode punctuation or a symbol (micromark)."
  (and char (memq (get-char-code-property char 'general-category) '(Pc Pd Ps Pe Pi Pf Po Sm Sc Sk So))))

(defun t3-shell-markdown--script-punctuation-p (char)
  "Non-nil when CHAR is CJK, fullwidth or Arabic punctuation.
This is stock's SCRIPT_PUNCTUATION."
  (and (or (<= #x3000 char #x303F) (<= #xFF00 char #xFFEF) (memq char '(?، ?؛ ?؟ ?۔)))
       (t3-shell-markdown--unicode-punctuation-p char)))

(defun t3-shell-markdown--url-trail-p (text i limit)
  "Non-nil when GFM reads TEXT from I to LIMIT as punctuation after a URL."
  (catch 'trail
    (while t
      (let ((char (and (< i limit) (aref text i))))
        (cond ((null char) (throw 'trail t))
              ((memq char '(?! ?\" ?' ?\) ?* ?, ?. ?: ?\; ?? ?_ ?~)) (cl-incf i))
              ((eq char ?&)
               (cl-incf i)
               (let ((from i))
                 (while (and (< i limit) (string-match-p "[A-Za-z]" (string (aref text i)))) (cl-incf i))
                 (unless (and (> i from) (< i limit) (eq (aref text i) ?\;)) (throw 'trail nil)))
               (cl-incf i))
              ((eq char ?\])
               (cl-incf i)
               (when (or (>= i limit) (memq (aref text i) '(?\( ?\[ ?\s ?\t ?\n ?\r))) (throw 'trail t)))
              (t (throw 'trail nil)))))))

(defun t3-shell-markdown--bare-url-end (text start end)
  "Where the bare URL in TEXT from START, running to END, stops being a link.
Ports micromark's GFM autolink path and trail rules, then stock's cut at CJK
and Arabic punctuation and its kept `_' and `~' suffixes."
  (let ((limit end) (open 0) (close 0) (i start) url-end)
    ;; A URL that is ASCII up to such a mark ends there.
    (when (string-match "[^!-~]" text start)
      (let ((at (match-beginning 0)))
        (when (and (< at end) (> at start) (t3-shell-markdown--script-punctuation-p (aref text at)))
          (setq limit at))))
    (while (and (not url-end) (< i limit))
      (let ((char (aref text i)))
        (cond ((eq char ?\() (cl-incf open) (cl-incf i))
              ((and (eq char ?\)) (< close open)) (cl-incf close) (cl-incf i))
              ((and (memq char '(?! ?\" ?& ?' ?\) ?* ?, ?. ?: ?\; ?? ?\] ?_ ?~))
                    (t3-shell-markdown--url-trail-p text i limit))
               (setq url-end i))
              (t (when (eq char ?\)) (cl-incf close)) (cl-incf i)))))
    (setq url-end (or url-end limit))
    ;; GFM drops trailing `_' and `~'; stock gives them back unless they close emphasis
    ;; opened right before the URL.
    (let* ((j url-end))
      (while (and (< j limit) (memq (aref text j) '(?_ ?~))) (cl-incf j))
      (let* ((suffix (substring text url-end j))
             (k start))
        (while (and (> k 0) (memq (aref text (1- k)) '(?* ?_ ?~))) (cl-decf k))
        (let ((closer (reverse (string-replace "*" "" (substring text k start)))))
          (when (and (not (string-empty-p closer)) (string-suffix-p closer suffix))
            (setq suffix (substring suffix 0 (- (length suffix) (length closer))))))
        (+ url-end (length suffix))))))

(defun t3-shell-markdown--autolink-domain-p (text start end)
  "Non-nil when GFM accepts the autolink domain in TEXT at START, before END.
Its last two dot-separated segments may not contain `_'."
  (let ((i start))
    (while (and (< i end) (string-match-p "[-._[:alnum:]]" (string (aref text i)))) (cl-incf i))
    (let* ((domain (string-trim-right (substring text start i) "[._]+"))
           (parts (split-string domain "\\.")))
      (and (not (string-empty-p domain))
           (not (string-search "_" (car (last parts))))
           (not (and (cdr parts) (string-search "_" (car (last parts 2)))))))))

(defun t3-shell-markdown--email-end (text start end)
  "End of the GFM email autolink in TEXT whose local part starts at START, or nil."
  (let ((i start) (case-fold-search nil))
    (while (and (< i end) (string-match-p "[A-Za-z0-9+._-]" (string (aref text i)))) (cl-incf i))
    (when (and (> i start) (< i end) (eq (aref text i) ?@))
      (cl-incf i)
      (let (dot data)
        (while (and (< i end)
                    (let ((char (aref text i)))
                      (cond ((eq char ?.)
                             (when (and (< (1+ i) end) (string-match-p "[A-Za-z0-9]" (string (aref text (1+ i)))))
                               (setq dot t) (cl-incf i) t))
                            ((string-match-p "[-_A-Za-z0-9]" (string char)) (setq data t) (cl-incf i) t)))))
        (and data dot (string-match-p "[A-Za-z]" (string (aref text (1- i)))) i)))))

(defun t3-shell-markdown--decode-entities (text)
  "Decode the numeric and common named character references in TEXT."
  (replace-regexp-in-string
   "&\\(#[0-9]+\\|#[xX][0-9A-Fa-f]+\\|[A-Za-z][A-Za-z0-9]*\\);"
   (lambda (entity)
     (let* ((name (substring entity 1 -1))
            (code (cond ((string-prefix-p "#x" name t) (string-to-number (substring name 2) 16))
                        ((string-prefix-p "#" name) (string-to-number (substring name 1))))))
       (cond ((not code)
              (or (cdr (assoc name '(("amp" . "&") ("lt" . "<") ("gt" . ">") ("quot" . "\"")
                                     ("apos" . "'") ("nbsp" . " ") ("mdash" . "—") ("ndash" . "–")
                                     ("hellip" . "…") ("rarr" . "→") ("larr" . "←") ("times" . "×")
                                     ("le" . "≤") ("ge" . "≥") ("ne" . "≠") ("bull" . "•") ("middot" . "·")
                                     ("copy" . "©") ("reg" . "®") ("trade" . "™"))))
                  entity))
             ((and (> code 0) (<= code #x10FFFF) (not (<= #xD800 code #xDFFF))) (string code))
             (t "�"))))
   text t t))

;; File-path heuristics from stock packages/shared/src/markdownLinks.ts
;; (inlineCodeFilePathCandidate, absoluteFilePathMatches, parseMarkdownFileLink).

(defconst t3-shell-markdown--file-position-regexp
  (rx ":" (+ digit) (? (or (seq ":" (+ digit)) (seq "-" (+ digit)))) eos))

(defconst t3-shell-markdown--posix-file-roots
  '("/Users/" "/home/" "/tmp/" "/var/" "/etc/" "/opt/" "/mnt/" "/Volumes/" "/private/" "/root/"
    "/usr/" "/bin/" "/sbin/" "/lib/" "/lib64/" "/srv/" "/dev/" "/proc/" "/sys/" "/run/" "/boot/"
    "/media/" "/workspace/" "/workspaces/"))

(defconst t3-shell-markdown--extensionless-file-names
  '("Makefile" "makefile" "GNUmakefile" "Dockerfile" "Containerfile" "Justfile" "justfile"
    "Rakefile" "Gemfile" "Procfile" "Brewfile" "Caddyfile" "Vagrantfile" "Jenkinsfile" "Podfile"
    "Fastfile" "BUILD" "WORKSPACE" "LICENSE" "LICENCE" "COPYING" "NOTICE" "AUTHORS"
    "CONTRIBUTORS" "CHANGELOG" "README" "CODEOWNERS"))

(defconst t3-shell-markdown--generic-hostname-tlds
  '("com" "net" "org" "io" "dev" "app" "ai" "co" "edu" "gov" "mil" "info" "biz" "xyz" "me" "tv"
    "gg" "chat" "cloud" "site" "online" "tech" "store" "link"))

;; `cc' is here so a hostname needs no position: `allocator.cc:217' names a C++ file.
(defconst t3-shell-markdown--country-hostname-tlds
  '("uk" "de" "fr" "nl" "se" "no" "fi" "dk" "pl" "ch" "at" "be" "es" "it" "pt" "eu" "us" "ca"
    "au" "nz" "jp" "kr" "cn" "br" "ru" "mx" "ie" "cz" "tr" "sg" "hk" "cc"))

(defconst t3-shell-markdown--file-name-word-regexp (rx (+ (or alnum (any "._$+@()[]-")))))

(defun t3-shell-markdown--file-position-p (path)
  (let ((case-fold-search nil)) (string-match-p t3-shell-markdown--file-position-regexp path)))

(defun t3-shell-markdown--strip-file-position (path)
  (replace-regexp-in-string t3-shell-markdown--file-position-regexp "" path t t))

(defun t3-shell-markdown--file-shaped-basename-p (basename)
  (let ((case-fold-search nil))
    (or (string-match-p (rx "." (+ (any "A-Za-z0-9_-")) eos) basename)
        (member basename t3-shell-markdown--extensionless-file-names))))

(defun t3-shell-markdown--elided-path-p (path)
  "Non-nil when PATH has a `...' or `…' segment, as in shortened paths."
  (string-match-p (rx (or bos (any "/\\")) (or (>= 3 ".") "…") (or (any "/\\") eos)) path))

(defun t3-shell-markdown--windows-absolute-path-p (path)
  (string-match-p (rx bos (or (seq (any "A-Za-z") ":" (any "/\\")) "\\\\")) path))

(defun t3-shell-markdown--hostname-like-p (segment position)
  (let ((labels (split-string (downcase segment) "\\.")))
    (and (not (string-prefix-p "." segment))
         (or (equal (downcase segment) "localhost")
             (string-match-p (rx bos (+ digit) (+ "." (+ digit)) eos) segment)
             (and (cdr labels)
                  (or (member (car (last labels)) t3-shell-markdown--generic-hostname-tlds)
                      (and (not position)
                           (member (car (last labels)) t3-shell-markdown--country-hostname-tlds))))))))

(defun t3-shell-markdown--spaced-absolute-file-path-p (text)
  "Non-nil when TEXT is an absolute path whose spaces sit in plain names.
Commands such as `/usr/bin/python3 -m venv .venv' are not paths."
  (when-let* ((root (and (string-match (rx bos (or "/" "~/" (seq (any "A-Za-z") ":" (any "/\\")))) text)
                         (match-string 0 text))))
    (let* ((body (t3-shell-markdown--strip-file-position (substring text (length root))))
           (segments (split-string body "[/\\]"))
           (segments (if (and (cdr segments) (string-empty-p (car (last segments)))) (butlast segments) segments))
           (word t3-shell-markdown--file-name-word-regexp)
           (first-space (string-search " " body)))
      (and (cl-every (lambda (segment)
                       (and (string-match-p (concat "\\`" word "\\(?: " word "\\)*\\'") segment)
                            (not (string-match-p (rx " " (+ "-") alpha) segment))))
                     segments)
           first-space
           (not (seq-some (lambda (folder) (member folder '("bin" "sbin")))
                          (butlast (split-string (substring body 0 first-space) "[/\\]"))))
           (or (string-match-p "[/\\]" (substring body first-space))
               (not (equal root "/"))
               (string-match-p (rx bos (or "Users" "home") (any "/\\")) body))
           (or (string-match-p "[/\\]\\'" body)
               (t3-shell-markdown--file-shaped-basename-p (car (last (split-string body "[/\\]")))))))))

(defun t3-shell-markdown-file-path-p (path)
  "Non-nil when PATH parses as a file, like stock parseMarkdownFileLink."
  (let ((bare (t3-shell-markdown--strip-file-position path))
        (word t3-shell-markdown--file-name-word-regexp)
        (name (rx (+ (or alnum (any "._$+()[]-"))))))
    (and (not (string-empty-p path))
         (not (string-prefix-p "#" path))
         (not (string-prefix-p "//" path))
         (not (and (not (t3-shell-markdown--windows-absolute-path-p path))
                   (string-match (rx bos (any "A-Za-z") (* (any "A-Za-z0-9+.-")) ":" (group (* anychar))) path)
                   (let ((rest (match-string 1 path)))
                     (or (string-prefix-p "//" rest)
                         (not (string-match-p (rx bos (+ digit) (? (any ":-") (+ digit)) eos) rest))))))
         (not (t3-shell-markdown--elided-path-p bare))
         (cond
          ((or (t3-shell-markdown--windows-absolute-path-p bare) (string-match-p (rx bos (or "~/" "./" "../")) bare)) t)
          ((string-prefix-p "/" bare)
           (or (seq-some (lambda (root) (string-prefix-p root path)) t3-shell-markdown--posix-file-roots)
               (t3-shell-markdown--file-position-p path)
               (t3-shell-markdown--file-shaped-basename-p (file-name-nondirectory path))))
          ((member bare t3-shell-markdown--extensionless-file-names) t)
          (t (let ((spaced (lambda (re) (concat re "\\(?: +" re "\\)*")))
                   (position "\\(?::[0-9]+\\(?::[0-9]+\\|-[0-9]+\\)?\\)?"))
               (or (string-match-p (concat "\\`\\(?:" (funcall spaced word) "/\\)+\\(?:"
                                           (funcall spaced word) position "\\)?\\'")
                                   path)
                   (string-match-p (concat "\\`" (funcall spaced name) "\\.[[:alnum:]_-]+\\'") bare))))))))

(defun t3-shell-markdown-inline-code-file-path (code)
  "The file path that inline CODE names, or nil when it reads as code."
  (let* ((case-fold-search nil)
         (trimmed (string-trim code))
         (candidate (if (t3-shell-markdown--windows-absolute-path-p trimmed) trimmed
                      (string-replace "\\" "/" trimmed)))
         (position (t3-shell-markdown--file-position-p candidate))
         (bare (t3-shell-markdown--strip-file-position candidate)))
    (when (and (not (string-empty-p trimmed))
               (not (string-search "`" trimmed))
               (or (not (string-match-p "[[:space:]]" trimmed))
                   (t3-shell-markdown--spaced-absolute-file-path-p trimmed))
               (or position (string-match-p "[/\\]" candidate))
               (not (t3-shell-markdown--elided-path-p bare))
               (or (string-match-p (rx bos (or "~/" "./" "../" "/")) candidate)
                   (t3-shell-markdown--windows-absolute-path-p candidate)
                   (let ((basename (car (last (split-string (string-trim-right bare "[/\\]+") "[/\\]")))))
                     (and (not (string-suffix-p "/" bare))
                          (not (t3-shell-markdown--hostname-like-p (car (split-string bare "/")) position))
                          (not (string-match-p (rx digit "." digit (* (not ".")) eos) basename))
                          (or (string-match-p (rx "." (+ (any "A-Za-z0-9_-")) eos) basename)
                              (member basename t3-shell-markdown--extensionless-file-names)
                              (and position
                                   (or (not (string-search "/" bare))
                                       (string-match-p (rx "." (+ (not (any "./\\"))) eos) basename)))))))
               (t3-shell-markdown-file-path-p candidate))
      candidate)))

(defvar t3-shell-markdown--file-groups nil
  "A cell holding an alist of basename to the files labelled in this message.
The alist only grows at its head, so an earlier value of it stays valid.")

(defun t3-shell-markdown--parent-label (file paths)
  "Shortest distinctive parent suffix of FILE among PATHS, at least two folders."
  (let* ((parts (butlast (split-string file "/" t)))
         (depth (min 2 (length parts)))
         (suffix (string-join (last parts depth) "/")))
    (while (and (< depth (length parts))
                (seq-some (lambda (other)
                            (and (not (equal file other))
                                 (equal suffix (string-join (last (butlast (split-string other "/" t)) depth) "/"))))
                          paths))
      (setq suffix (string-join (last parts (cl-incf depth)) "/")))
    (unless (string-empty-p suffix) suffix)))

(defun t3-shell-markdown-file-label (path)
  "Display PATH with a distinguishing parent and optional line range."
  (pcase-let* ((`(,file ,line ,column ,end) (t3-shell-markdown-file-position path))
               (file (directory-file-name (string-replace "\\" "/" file)))
               (name (file-name-nondirectory file))
               (paths (when t3-shell-markdown--file-groups
                        (let ((known (cdr (assoc name (car t3-shell-markdown--file-groups)))))
                          (if (member file known) known
                            (push (cons name (cons file known)) (car t3-shell-markdown--file-groups))
                            (cons file known))))))
    (string-join (delq nil (list (if (string-empty-p name) file name)
                                 (and (cdr paths) (t3-shell-markdown--parent-label file paths))
                                 (cond ((and line end (> end line)) (format "L%d–%d" line end))
                                       ((and line column) (format "L%d:C%d" line column))
                                       (line (format "L%d" line)))))
                 " · ")))

(defun t3-shell-markdown--prose-file-paths (text)
  "(INDEX . PATH) for each complete absolute file path in prose TEXT.
A path needs a filesystem root or a position: `/api/users.json' stays a route."
  (let ((start 0) paths)
    (while (string-match (rx (group (or bos (any " \t\n\r\f\v([\"'")))
                             (group "/" (+ (not (any " \t\n\r\f\v<>\"'`")))))
                         text start)
      (let* ((index (match-beginning 2))
             (source (match-string 2 text))
             (parens (- (cl-count ?\( source) (cl-count ?\) source)))
             (brackets (- (cl-count ?\[ source) (cl-count ?\] source)))
             (end (length source)))
        (setq start (match-end 0))
        (catch 'done
          (while (> end 0)
            (let ((char (aref source (1- end))))
              (cond ((and (eq char ?\)) (< parens 0)) (cl-incf parens))
                    ((and (eq char ?\]) (< brackets 0)) (cl-incf brackets))
                    ((not (memq char '(?. ?, ?\; ?! ?? ?:))) (throw 'done nil))))
            (cl-decf end)))
        (let ((path (substring source 0 end)))
          (unless (or (and (string-suffix-p "/" path) (string-prefix-p "..." (substring source end)))
                      (not (or (seq-some (lambda (root) (string-prefix-p root path)) t3-shell-markdown--posix-file-roots)
                               (t3-shell-markdown--file-position-p path)))
                      (not (or (t3-shell-markdown--file-position-p path)
                               (t3-shell-markdown--file-shaped-basename-p (file-name-nondirectory path))))
                      (not (t3-shell-markdown-file-path-p path)))
            (push (cons index path) paths)))))
    (nreverse paths)))

(defun t3-shell-markdown--directive-attributes (text)
  "Parse micromark directive attributes TEXT, without braces.
Return an alist, or `invalid'."
  (let ((position 0) attributes)
    (catch 'done
      (while t
        (when (string-match "[ \t]*" text position) (setq position (match-end 0)))
        (cond
         ((= position (length text)) (throw 'done (nreverse attributes)))
         ((eq (string-match "[#.][^] \t\n\"'<=>`{}#.]+" text position) position)
          (setq position (match-end 0)))
         ((eq (string-match (concat "\\([A-Za-z_:][A-Za-z0-9_.:-]*\\)"
                                    "\\(?:[ \t]*=[ \t]*\\(?:\"\\([^\"]*\\)\"\\|'\\([^']*\\)'"
                                    "\\|\\([^ \t\n\"'<=>`{}]+\\)\\)\\)?")
                            text position)
              position)
          (push (cons (intern (match-string 1 text))
                      (t3-shell-markdown--decode-entities
                       (or (match-string 2 text) (match-string 3 text) (match-string 4 text) "")))
                attributes)
          (setq position (match-end 0)))
         (t (throw 'done 'invalid)))))))

(defun t3-shell-markdown--codex-citation (attributes)
  "(LABEL . HREF) stock makes for Codex citation ATTRIBUTES, or nil (resolveCodexFileCitationLink)."
  (when-let* (((listp attributes))
              (path (string-trim (or (alist-get 'path attributes) "")))
              ((not (string-empty-p path))))
    (let* ((line (let ((value (string-trim (or (alist-get 'line_range_start attributes) ""))))
                   (and (string-match-p "\\`[0-9]+\\'" value) (> (string-to-number value) 0)
                        (string-to-number value))))
           (destination (string-replace "?" "%3F" (string-replace "#" "%23" (string-replace "%" "%25" path))))
           (destination (if (or (t3-shell-markdown-file-path-p destination)
                                (let ((case-fold-search t)) (string-match-p "\\`\\(?:[a-z][a-z0-9+.-]*:\\|[\\/]\\)" path)))
                            destination
                          (concat "./" destination)))
           (normalized (replace-regexp-in-string "/+\\'" "" (string-replace "\\" "/" path)))
           (label (let ((base (car (last (split-string normalized "/")))))
                    (if (string-empty-p base) (if (string-empty-p normalized) "File" normalized) base))))
      (cons label (if line (format "%s#L%d" destination line) destination)))))

(defun t3-shell-markdown--editor-file-path (url)
  "The file path in an editor URL such as vscode://file/a.ts:3, or nil.
Stock keeps only the schemes of `goto' editors, never zed
\(isLocalEditorFileUrl)."
  (let ((case-fold-search t))
    (when (string-match "\\`\\(?:cursor\\|vscode\\|vscode-insiders\\|vscodium\\)://file\\(/[^?#]*\\)" url)
      (let ((path (match-string 1 url)))
        (and (> (length path) 1) path)))))

(defun t3-shell-markdown-link-target-p (destination)
  "Non-nil when stock makes a link to DESTINATION actionable.
T3 thread, quote and prompt links, web links with a host, mail, fragments,
editor file URLs and workspace files are; other schemes such as
javascript: or zed: are not."
  (let ((case-fold-search t))
    (cond
     ((string-match-p "\\`\\(?:t3-thread://v[12]/\\|t3-citation://v1/\\|t3code://\\|https://app\\.t3\\.codes/\\)" destination) t)
     ((string-match-p "\\`https?:" destination)
      (and (string-match-p "\\`https?://[^/?#\\\\[:space:][:cntrl:]]" destination)
           (not (string-match-p "[[:space:][:cntrl:]\\\\]" destination))))
     ((string-match-p "\\`mailto:" destination) t)
     ((string-prefix-p "#" destination) t)
     ((t3-shell-markdown--editor-file-path destination) t)
     ((string-prefix-p "//" destination) nil)
     ((string-empty-p destination) nil)
     (t (or (string-match-p "\\`\\(?:file:\\|[A-Za-z]:[/\\\\]\\)" destination)
            (not (string-match-p "\\`[A-Za-z][A-Za-z0-9+.-]*:[^0-9]" destination)))))))

(defconst t3-shell-markdown--autolink-schemes
  "\\`\\(?:http\\|https\\|mailto\\|file\\|t3-thread\\|cursor\\|vscode\\|vscode-insiders\\|vscodium\\):"
  "Schemes stock keeps in `<scheme:...>' autolinks.")

(defun t3-shell-markdown--prose-links (text)
  "Return (START LABEL DESTINATION END) for paths and bare emails in TEXT."
  (let ((links (mapcar (lambda (path)
                         (list (car path) nil
                               (cdr path) (+ (car path) (length (cdr path)))))
                       (t3-shell-markdown--prose-file-paths text)))
        (pos 0))
    (while (setq pos (string-search "@" text pos))
      (let ((begin pos))
        (while (and (> begin 0) (string-match-p "[A-Za-z0-9+._-]" (string (aref text (1- begin)))))
          (cl-decf begin))
        (when-let* (((or (zerop begin) (/= (aref text (1- begin)) ?/)))
                    (end (t3-shell-markdown--email-end text begin (length text)))
                    (email (substring text begin end)))
          (push (list begin email (concat "mailto:" email) end) links)))
      (cl-incf pos))
    (sort links :key #'car)))

(defun t3-shell-markdown-inline (text &optional base-face links-only)
  "Render inline Markdown in TEXT; add BASE-FACE under the result.
With LINKS-ONLY, only links become live and lose their markup; emphasis
and code markers stay as typed (sent prompts)."
  (let ((out '()) (pos 0) (n (length text)) open brackets unclosed-tags
        (preview (listp t3-shell-markdown--constructs))
        (unclosed (list 'unclosed))
        (prose (t3-shell-markdown--prose-links text)))
    (cl-labels ((emit (string &rest props)
                  (let ((s (copy-sequence string)))
                    (when props (add-text-properties 0 (length s) props s))
                    (push s out)))
                (emit-link (label destination &rest props)
                  (let ((label (or (and t3-shell-markdown-link-label-function
                                        (funcall t3-shell-markdown-link-label-function destination label))
                                   label)))
                    (apply #'emit label (append props (t3-shell-markdown--link-props destination)))))
                (delimiter (marker start end face)
                  ;; Leave the opener visible until its closer arrives, including while streaming.
                  ;; `open' lists the nearest opener first.
                  (let ((pending (assoc marker open))
                        (left (and (> start 0) (aref text (1- start))))
                        (right (and (< end n) (aref text end))))
                    (cond
                     ((and (string-prefix-p "_" marker) left right
                           (string-match-p "[[:alnum:]]" (string left))
                           (string-match-p "[[:alnum:]]" (string right)))
                      (emit marker))
                     ((and pending (not (eq out (cdr pending))) left
                           (not (memq left '(?\s ?\t ?\n))))
                      (cl-loop for tail on out until (eq tail (cdr pending))
                               do (add-face-text-property 0 (length (car tail)) face t (car tail)))
                      (when preview (t3-shell-markdown--construct (cadr pending) marker))
                      (setcar (cdr pending) "")
                      (setq open (delq pending open)))
                     (t
                      (emit marker)
                      (when (and right (not (memq right '(?\s ?\t ?\n))))
                        (push (cons marker out) open))))))
                (next-markup ()
                  ;; Prose links take precedence over markup inside them (e.g. underscores).
                  (while (and prose (< (caar prose) pos)) (pop prose))
                  (let ((found (string-match t3-shell-markdown--inline-regexp text pos)))
                    (while (and prose (<= (caar prose) (or found n)))
                      (pcase-let ((`(,start ,label ,dest ,end) (pop prose)))
                        (when (< pos start) (emit (substring text pos start)))
                        (save-match-data (emit-link (cond (preview (substring text start end))
                                                          (label)
                                                          ((t3-shell-markdown-file-label dest)))
                                                    dest))
                        (setq pos end)
                        (while (and prose (< (caar prose) pos)) (pop prose))
                        (when (and found (< found pos))
                          (setq found (string-match t3-shell-markdown--inline-regexp text pos)))))
                    found)))
      (while (< pos n)
        (if (not (next-markup))
            (progn (emit (substring text pos)) (setq pos n))
          (let* ((mstart (match-beginning 0)) (mend (match-end 0))
                 (group (seq-find #'match-beginning '(1 2 3 4 9 5 6 8 10 11 12 13 14 15 16)))
                 (matched (match-string 0 text))
                 (sub (match-string group text))
                 (before (and (> mstart 0) (aref text (1- mstart))))
                 (next mend))
            (when (< pos mstart) (emit (substring text pos mstart)))
            (pcase group
              (1                        ; code span
               (let* ((ticks sub) (end (t3-shell-markdown--code-end text mstart unclosed)))
                 (if (not end)
                     (emit ticks)
                   (let* ((source (substring text mend (- end (length ticks))))
                          (raw (if links-only source (string-replace "\n" " " source)))
                          (code (if (and (not links-only) (> (length raw) 1) (string-prefix-p " " raw) (string-suffix-p " " raw)
                                         (string-match-p "[^ ]" raw))
                                    (substring raw 1 -1) raw))
                          (path (and (not preview) (t3-shell-markdown-inline-code-file-path code))))
                     (when preview (t3-shell-markdown--construct (substring text mstart end)))
                     (when links-only (emit ticks))
                     (cond ((and path links-only)
                            (emit code 't3-shell-link path 'mouse-face 'highlight 'keymap t3-shell-markdown-link-map
                                  'follow-link t 'help-echo (concat "Open " path)))
                           (path (emit (t3-shell-markdown-file-label path) 'face '(t3-shell-markdown-code underline) 't3-shell-code code
                                       't3-shell-link path 'mouse-face 'highlight 'keymap t3-shell-markdown-link-map
                                       'follow-link t 'help-echo (concat "Open " path)))
                           (links-only (emit code))
                           (t (emit code 'face 't3-shell-markdown-code 't3-shell-code code)))
                     (when links-only (emit ticks))
                     (setq next end)))))
              (2                        ; [ ... ]
               (let* ((image (string-prefix-p "!" sub))
                      (close (progn
                               (unless brackets
                                 (setq brackets (save-match-data
                                                  (t3-shell-markdown--brackets text (list 'unclosed)))))
                               (gethash mend brackets)))
                      (label-text (and close (substring text mend close)))
                      (dest (and close (t3-shell-markdown--link-destination text (1+ close)))))
                 (cond
                  ;; These show text that is not in the source.
                  ((and preview (or (and image dest) (equal label-text "") (string-prefix-p "^" (or label-text ""))))
                   (setq next (if dest (cdr dest) (1+ close)))
                   (emit (substring text mstart next)))
                  ;; [^label]: a footnote call, when the document defines it.
                  ((and close (not image) (string-prefix-p "^" label-text)
                        (member (downcase (substring label-text 1)) t3-shell-markdown--footnotes)
                        (not (string-match-p "[ \t\n]" label-text)))
                   (let ((name (downcase (substring label-text 1))))
                     (emit-link (format "[%s]" (substring label-text 1)) (concat "#fn-" name)
                                't3-shell-markdown-anchor (concat "fnref-" name))
                     (setq next (1+ close))))
                  (dest
                   (let ((label (t3-shell-markdown-inline label-text nil links-only)))
                     (cond (image
                            ;; `t3-shell-figures' draws the image over this label.
                            (let ((text (concat "🖼 " (substring-no-properties
                                                      (if (string-empty-p label) (car dest) label)))))
                              (if (t3-shell-markdown-link-target-p (car dest))
                                  (apply #'emit text 't3-shell-figure (list 'image (car dest) text)
                                         (t3-shell-markdown--link-props (car dest)))
                                (emit text))))
                           ((t3-shell-markdown-link-target-p (car dest))
                            (emit-link (if (string-empty-p label) (car dest) label) (car dest)))
                           (t (emit label)))
                     (setq next (cdr dest))
                     (when preview (t3-shell-markdown--construct (substring text mstart next)))))
                  ;; Full, collapsed and shortcut references.
                  ((and close (not image)
                        (let* ((after (1+ close))
                               (ref (and (< after n) (eq (aref text after) ?\[)
                                         (let ((end (string-search "]" text after)))
                                           (and end (not (string-search "\n" (substring text after end)))
                                                (cons (substring text (1+ after) end) (1+ end))))))
                               (key (t3-shell-markdown--label-key
                                     (if (or (null ref) (string-empty-p (car ref))) label-text (car ref))))
                               (target (cdr (assoc key t3-shell-markdown--definitions))))
                          (when target
                            (let ((label (t3-shell-markdown-inline label-text nil links-only)))
                              (if (t3-shell-markdown-link-target-p target) (emit-link label target) (emit label)))
                            (setq next (if ref (cdr ref) (1+ close)))
                            (when preview (t3-shell-markdown--construct (substring text mstart next)))
                            t))))
                  (t (emit sub)))))
              ((or 3 4)                 ; <autolink>
               (let ((href (substring sub 1 -1)))
                 (cond ((and (= group 3) (not (string-match-p t3-shell-markdown--autolink-schemes href)))
                        (emit sub))
                       (t (when preview (t3-shell-markdown--construct sub))
                          (emit-link href (if (= group 4) (concat "mailto:" href) href))))))
              (9                        ; <a href="...">label</a>
               (let ((close (and t3-shell-markdown--raw-html (not links-only)
                                 (string-match "</[aA][ \t\n]*>" text mend) (match-beginning 0)))
                     (close-end (match-end 0)))
                 (if (and close
                          (string-match (rx (any " \t") "href" (* (any " \t")) "=" (* (any " \t"))
                                            (or (seq "\"" (group-n 1 (* (not (any "\"")))) "\"")
                                                (seq "'" (group-n 1 (* (not (any "'")))) "'")))
                                        sub)
                          (> close mend)
                          (not (string-match-p "\n[ \t]*\n" (substring text mend close))))
                     (let ((href (t3-shell-markdown--decode-entities (match-string 1 sub))))
                       (if (t3-shell-markdown-link-target-p href)
                           (emit-link (substring text mend close) href)
                         (emit (substring text mend close)))
                       (setq next close-end))
                   (emit sub))))
              (5                        ; bare http(s) URL
               (let* ((host (+ mstart (if (memq (aref text (+ mstart 4)) '(?s ?S)) 8 7)))
                      (end (and (not (and before (string-match-p "[A-Za-z]" (string before))))
                                (< host n)
                                (not (t3-shell-markdown--unicode-punctuation-p (aref text host)))
                                (t3-shell-markdown--autolink-domain-p text host mend)
                                (t3-shell-markdown--bare-url-end text mstart mend))))
                 (if (and end (> end host))
                     (progn (emit-link (substring text mstart end) (substring text mstart end)) (setq next end))
                   (emit (substring text mstart (1+ mstart))) (setq next (1+ mstart)))))
              (6                        ; www.
               (let ((end (and (or (null before) (memq before '(?\s ?\t ?\n ?\r ?\f))
                                   (t3-shell-markdown--unicode-punctuation-p before))
                               (t3-shell-markdown--autolink-domain-p text mstart mend)
                               (t3-shell-markdown--bare-url-end text mstart mend))))
                 (if (and end (> end (+ mstart 4)))
                     (progn (emit-link (substring text mstart end) (concat "http://" (substring text mstart end)))
                            (setq next end))
                   (emit (substring text mstart (1+ mstart))) (setq next (1+ mstart)))))
              (8                        ; :codex-file-citation[...]{...}
               (let ((link (and (not preview) (not (memq before '(?: ?\\)))
                                (string-match "\\`\\(?:\\[[^]\n]*\\]\\)?{\\(.*\\)}\\'" sub)
                                (t3-shell-markdown--codex-citation
                                 (t3-shell-markdown--directive-attributes (match-string 1 sub))))))
                 (if link (emit-link (t3-shell-markdown-file-label (cdr link)) (cdr link))
                   (emit (substring text mstart (1+ mstart))) (setq next (1+ mstart)))))
              (_
               (cond
                ((or links-only (and preview (memq group '(14 15)))) (emit matched))
                ((= group 10) (delimiter sub mstart mend 'bold))
                ((= group 11) (delimiter sub mstart mend '((:strike-through t))))
                ((= group 12) (delimiter sub mstart mend 'italic))
                ;; An escaped `<' is only a `<': a web URL after it is still a bare link (stock).
                ((= group 13)
                 (when preview (t3-shell-markdown--construct sub))
                 (emit (substring sub 1)))
                ((= group 14) (emit (t3-shell-markdown--decode-entities sub)))
                ((= group 15) (emit "\n"))
                ((not t3-shell-markdown--raw-html) (emit sub))
                ((string-match-p "\\`<[bB][rR]" sub) (emit "\n"))
                (t
                 (let* ((tag (downcase (progn (string-match "[A-Za-z]+" sub) (match-string 0 sub))))
                        (element (assoc tag t3-shell-markdown--html-faces))
                        (close (and element (not (member tag unclosed-tags))
                                    (let ((case-fold-search t)) (string-match (concat "</" tag ">") text mend)))))
                   (if (not close)
                       (progn (push tag unclosed-tags) (emit sub))
                     (setq next (match-end 0))
                     (let ((inner (t3-shell-markdown-inline (substring text mend close))))
                       (when (cdr element) (add-face-text-property 0 (length inner) (cdr element) t inner))
                       (push inner out))))))))
            (setq pos (max next (1+ pos)))))))
    (let ((result (apply #'concat (nreverse out))))
      (when base-face (add-face-text-property 0 (length result) base-face t result))
      result)))

;;;; Code blocks

(defvar t3-shell-markdown--fontify-cache (make-hash-table :test #'equal :size 64))

(defun t3-shell-markdown--usable-mode (mode)
  "MODE when it can fontify here without prompting.
A tree-sitter mode needs its grammar."
  (and mode (fboundp mode)
       (or (not (string-match "\\`\\(.*\\)-ts-mode\\'" (symbol-name mode)))
           (and (fboundp 'treesit-language-available-p)
                (treesit-language-available-p
                 (intern (pcase (match-string 1 (symbol-name mode))
                           ("c++" "cpp") ("js" "javascript") (name name))))))
       mode))

(defun t3-shell-markdown--mode (language)
  (let ((mode (cdr (assoc (downcase (or language "")) t3-shell-markdown-languages))))
    (or (t3-shell-markdown--usable-mode mode)
        ;; Fall back from a tree-sitter mode without a grammar to a classic sibling.
        (and mode (string-match "\\`\\(.*\\)-ts-mode\\'" (symbol-name mode))
             (seq-some #'t3-shell-markdown--usable-mode
                       (list (intern (concat (match-string 1 (symbol-name mode)) "-mode"))
                             (and (member (match-string 1 (symbol-name mode)) '("typescript" "tsx")) 'js-mode)))))))

(defvar diff-refine)

(defun t3-shell-markdown-fontify (code language)
  "CODE fontified as LANGUAGE (face properties); cached."
  (let ((mode (t3-shell-markdown--mode language)))
    (if (or (null mode) (> (length code) t3-shell-markdown-fontify-limit))
        (copy-sequence code)
      (let ((key (cons mode code)))
        (or (gethash key t3-shell-markdown--fontify-cache)
            (let ((result
                   (condition-case nil
                       (with-temp-buffer
                         ;; Diff mode knows a line only by its end.
                         (insert code "\n")
                         ;; Some modes report how they guessed the indentation.
                         (let ((inhibit-message t) (message-log-max nil)
                               ;; It runs `diff' for each hunk, and marks with overlays, which
                               ;; the string below does not keep.
                               (diff-refine nil))
                           (delay-mode-hooks (funcall mode))
                           (font-lock-ensure))
                         (let ((s (buffer-substring (point-min) (1- (point-max)))) (pos 0))
                           ;; One property for the look: what is added to `face' later must show too.
                           (while (< pos (length s))
                             (let ((next (next-single-property-change pos 'font-lock-face s (length s)))
                                   (face (get-text-property pos 'font-lock-face s)))
                               (when face (add-face-text-property pos next face t s))
                               (setq pos next)))
                           (remove-text-properties 0 (length s) '(fontified nil font-lock-face nil) s)
                           s))
                     (error (copy-sequence code)))))
              (when (> (hash-table-count t3-shell-markdown--fontify-cache) 400)
                (clrhash t3-shell-markdown--fontify-cache))
              (puthash key result t3-shell-markdown--fontify-cache)))))))

(defun t3-shell-markdown--code-block (language lines &optional closed)
  "Format code fence LINES for LANGUAGE; fontify only when CLOSED."
  (let* ((code (string-join lines "\n"))
         (body (if closed (t3-shell-markdown-fontify code language) (copy-sequence code)))
         (label (if (t3-shell-string-p language)
                    (propertize (concat language "\n") 'face 't3-shell-markdown-code-language)
                  "")))
    ;; The last line's colour reaches the window edge too, as a diff's other lines do.
    (setq body (concat body (propertize "\n" 'face (and (not (string-empty-p body))
                                                        (get-text-property (1- (length body)) 'face body)))))
    (add-face-text-property 0 (length body) 't3-shell-markdown-code-block t body)
    (put-text-property 0 (length body) 't3-shell-code code body)
    (put-text-property 0 (length body) 't3-shell-code-language language body)
    ;; `t3-shell-code' marks inline code too; this marks a whole block.
    (put-text-property 0 (length body) 't3-shell-code-block t body)
    ;; `t3-shell-figures' draws a closed Mermaid fence over its source.
    (when (and closed (equal (downcase (or language "")) "mermaid") (not (string-blank-p code)))
      (put-text-property 0 (length code) 't3-shell-figure (list 'mermaid code) body))
    (concat label body)))

(defun t3-shell-string-p (value)
  (and (stringp value) (not (string-empty-p value))))

;;;; Tables

(defun t3-shell-markdown--split-row (line)
  (let* ((s (string-trim line))
         (s (if (string-prefix-p "|" s) (substring s 1) s))
         (s (if (and (string-suffix-p "|" s) (not (string-suffix-p "\\|" s))) (substring s 0 -1) s))
         (cells '()) (cell "") (i 0) code-end)
    (while (< i (length s))
      (let ((c (aref s i)))
        (cond ((and (eq c ?\\) (< (1+ i) (length s)) (eq (aref s (1+ i)) ?|))
               (setq cell (concat cell "|")) (cl-incf i))
              ((eq c ?`)
               (unless (and code-end (< i code-end))
                 (setq code-end (t3-shell-markdown--code-end s i)))
               (setq cell (concat cell "`")))
              ((and (eq c ?|) (not (and code-end (< i code-end)))) (push cell cells) (setq cell ""))
              (t (setq cell (concat cell (string c))))))
      (cl-incf i))
    (push cell cells)
    (mapcar #'string-trim (nreverse cells))))

(defun t3-shell-markdown--separator-p (line)
  (string-match-p "\\`[ \t]*|?[ \t]*:?-+:?[ \t]*\\(|[ \t]*:?-+:?[ \t]*\\)*|?[ \t]*\\'" line))

(defvar t3-shell-markdown-table-width nil
  "Available columns for tables, or nil for unconstrained rendering.")

(defvar t3-shell-markdown--whole-width nil
  "`t3-shell-markdown-table-width' outside any list item, quote or details.")

(defvar t3-shell-markdown-notes 'unused
  "What the current render read besides its text, newest first.
While this is a list, tables add (width WIDTH) to it with
`t3-shell-markdown-note', and so can the caller's label and details
functions, so the caller knows when the result is out of date.")

(defun t3-shell-markdown-note (note)
  "Add NOTE to `t3-shell-markdown-notes', unless nobody reads them."
  (when (listp t3-shell-markdown-notes) (push note t3-shell-markdown-notes)))

(defun t3-shell-markdown--fit-columns (widths limit)
  "Share LIMIT between WIDTHS, leaving narrow columns at natural width.
Return nil when even a compact grid would be unreadable."
  (if (not limit) widths
    (let* ((count (length widths))
           (left (- limit 1 (* 3 count)))
           (sorted (sort (copy-sequence widths) #'<)))
      (while (and sorted (<= (car sorted) (/ left count)))
        (cl-decf left (pop sorted))
        (cl-decf count))
      (cond ((null sorted) widths)
            ((>= (/ left count) 5)
             (let ((cap (/ left count)))
               (mapcar (lambda (width) (min width cap)) widths)))))))

;; `string-glyph-split' never returns when the current buffer is on display and
;; shorter than STRING: Emacs then reports the composition that ends at a
;; position as the one there.
(defun t3-shell-markdown--glyphs (string)
  "Split STRING into characters, keeping each composed sequence whole."
  (let ((start 0) (length (length string)) glyphs)
    (while (< start length)
      (let* ((found (find-composition start (1+ start) string))
             (end (if (and found (= (car found) start) (> (cadr found) start)) (cadr found) (1+ start))))
        (push (substring string start end) glyphs)
        (setq start end)))
    (nreverse glyphs)))

(defun t3-shell-markdown--cell-width (cell)
  "The width of CELL's longest line."
  (apply #'max (mapcar #'string-width (split-string cell "\n"))))

(defun t3-shell-markdown--wrap-cell (cell width)
  "Split CELL into lines at WIDTH, keeping text properties and whole glyphs."
  (cond
   ((string-search "\n" cell)
    (mapcan (lambda (line) (t3-shell-markdown--wrap-cell line width)) (split-string cell "\n")))
   ((<= (string-width cell) width) (list cell))
   (t
    (let ((start 0) (pos 0) (used 0) space lines)
      (dolist (glyph (t3-shell-markdown--glyphs cell))
        (let ((size (string-width glyph)))
          (when (and (> pos start) (> (+ used size) width))
            (let ((end (if (equal glyph " ") pos (or space pos))))
              (push (string-trim-right (substring cell start end)) lines)
              (setq start end space nil used (string-width (substring cell start pos)))))
          (cl-incf pos (length glyph))
          (if (and (zerop used) (equal glyph " "))
              (setq start pos)
            (cl-incf used size)
            (when (equal glyph " ") (setq space pos)))))
      (when (< start pos) (push (substring cell start) lines))
      (nreverse lines)))))

(defun t3-shell-markdown--table-row (row widths aligns header)
  "Render ROW across as many aligned lines as its cells need."
  (let ((cells (cl-mapcar #'t3-shell-markdown--wrap-cell row widths))
        (bar (propertize "│" 'face 't3-shell-markdown-table-border))
        lines)
    (while (seq-some #'identity cells)
      (let* ((column 0)
             (parts
              (cl-mapcar
               (lambda (chunks width align)
                 (cl-incf column (+ width 3))
                 (let* ((cell (copy-sequence (or (car chunks) "")))
                        (pad (- width (string-width cell)))
                        (left (pcase align ('right pad) ('center (/ pad 2)) (_ 0))))
                   (when header (add-face-text-property 0 (length cell) 't3-shell-markdown-table-header t cell))
                   ;; See `t3-shell-markdown-align-tables'.
                   (concat " " (make-string left ?\s) cell
                           (propertize (make-string (1+ (- pad left)) ?\s) 't3-shell-table-gap column))))
               cells widths aligns)))
        (push (concat bar (string-join parts bar) bar "\n") lines))
      (setq cells (mapcar #'cdr cells)))
    (apply #'concat (nreverse lines))))

(defun t3-shell-markdown--shift-tables (text columns)
  "Note that the tables in TEXT start COLUMNS further in; return TEXT."
  (let ((pos 0) (end (length text)))
    (while (< pos end)
      (let ((next (next-single-property-change pos 't3-shell-table-gap text end))
            (column (get-text-property pos 't3-shell-table-gap text)))
        (when column (put-text-property pos next 't3-shell-table-gap (+ column columns) text))
        (setq pos next))))
  text)

(defun t3-shell-markdown-align-tables (text)
  "Draw the borders of TEXT's tables at their columns; return TEXT.
A graphic display draws CJK, emoji and some fonts at other widths than the
columns they count for.  Call this when TEXT has its final `line-prefix'.
Modifies TEXT."
  (let ((pos 0) (end (length text)))
    (while (< pos end)
      (let ((next (next-single-property-change pos 't3-shell-table-gap text end)))
        (when-let* ((column (get-text-property pos 't3-shell-table-gap text))
                    (prefix (or (get-text-property pos 'line-prefix text) "")))
          (put-text-property
           pos next 'display
           ;; In widths of the text here, which may be scaled.
           `(when (display-graphic-p) . (space :align-to (,(+ column (string-width prefix)) . width)))
           text))
        (setq pos next))))
  text)

(defun t3-shell-markdown--table (lines)
  "Render table LINES (header, separator, body rows) with box-drawing borders."
  (let* ((source (mapcar #'t3-shell-markdown--split-row (cons (car lines) (cddr lines))))
         (header (mapcar #'t3-shell-markdown-inline (car source)))
         (aligns (mapcar (lambda (cell)
                           (cond ((and (string-prefix-p ":" cell) (string-suffix-p ":" cell)) 'center)
                                 ((string-suffix-p ":" cell) 'right)
                                 (t 'left)))
                         (t3-shell-markdown--split-row (cadr lines))))
         (columns (length header))
         (source (mapcar (lambda (row) (append (seq-take row columns)
                                               (make-list (max 0 (- columns (length row))) "")))
                         source))
         (rows (mapcar (lambda (row) (mapcar #'t3-shell-markdown-inline row)) (cdr source)))
         (widths (cl-loop for i below columns
                          collect (apply #'max 1 (mapcar (lambda (row) (t3-shell-markdown--cell-width (nth i row)))
                                                         (cons header rows)))))
         (widths (t3-shell-markdown--fit-columns widths t3-shell-markdown-table-width))
         (border (lambda (left mid right)
                   (propertize (concat left (mapconcat (lambda (w) (make-string (+ w 2) ?─)) widths mid) right "\n")
                               'face 't3-shell-markdown-table-border)))
         (table
          (if widths
              (concat (funcall border "┌" "┬" "┐")
                      (t3-shell-markdown--table-row header widths aligns t)
                      (funcall border "├" "┼" "┤")
                      (mapconcat (lambda (row) (t3-shell-markdown--table-row row widths aligns nil)) rows "")
                      (funcall border "└" "┴" "┘"))
            ;; Stack label/value pairs rather than losing columns in narrow windows.
            (mapconcat
             (lambda (row)
               (mapconcat
                (lambda (cell)
                  (string-join (t3-shell-markdown--wrap-cell cell t3-shell-markdown-table-width) "\n"))
                (cl-mapcar (lambda (name value) (concat name ": " value)) header row) "\n"))
             (or rows (list (make-list columns ""))) "\n\n"))))
    (t3-shell-markdown-note (list 'width t3-shell-markdown--whole-width))
    ;; For `t3-shell-copy-block' (stock's Copy table): the plain cells and their Markdown.
    (add-text-properties 0 (length table)
                         (list 't3-shell-table
                               (mapcar (lambda (row) (mapcar #'substring-no-properties row)) (cons header rows))
                               't3-shell-table-source source)
                         table)
    table))

;;;; Copying

(defun t3-shell-markdown--csv-field (cell)
  (if (string-match-p "[,\"\n]" cell) (concat "\"" (string-replace "\"" "\"\"" cell) "\"") cell))

(defun t3-shell-copy-block (&optional csv)
  "Copy the code block or table at point, as stock's Copy code and Copy table.
A table copies as Markdown; with a prefix argument, as comma-separated values."
  (interactive "P" t3-shell-mode t3-shell-viewport-view-mode t3-shell-recall-reader-mode t3-shell-forge-detail-mode)
  (let ((code (get-text-property (point) 't3-shell-code))
        (table (get-text-property (point) 't3-shell-table)))
    (cond
     (table
      (kill-new (if csv
                    (mapconcat (lambda (row) (mapconcat #'t3-shell-markdown--csv-field row ",")) table "\n")
                  (let ((table (get-text-property (point) 't3-shell-table-source))
                        (line (lambda (row) (concat "| " (mapconcat (lambda (c) (string-replace "|" "\\|" c)) row " | ") " |"))))
                    (concat (funcall line (car table)) "\n"
                            (funcall line (make-list (length (car table)) "---"))
                            (mapconcat (lambda (row) (concat "\n" (funcall line row))) (cdr table) "")))))
      (message "Copied the table%s" (if csv " as CSV" "")))
     (code (kill-new code) (message "Copied the code"))
     (t (user-error "No code block or table here")))))

;;;; Blocks

(defun t3-shell-markdown--columns (line)
  "The width of LINE's indentation; a tab reaches the next multiple of four."
  (let ((column 0) (i 0) (n (length line)))
    (while (and (< i n) (memq (aref line i) '(?\s ?\t)))
      (setq column (if (eq (aref line i) ?\t) (* 4 (1+ (/ column 4))) (1+ column)))
      (cl-incf i))
    column))

(defun t3-shell-markdown--dedent (line columns)
  "LINE without the first COLUMNS columns of its indentation."
  (let ((width (t3-shell-markdown--columns line)))
    (concat (make-string (max 0 (- width columns)) ?\s) (string-trim-left line "[ \t]+"))))

(defconst t3-shell-markdown--rule-regexp "\\`[ \t]*\\([-*_]\\)[ \t]*\\(\\1[ \t]*\\)\\{2,\\}\\'"
  "A horizontal rule.")

(defun t3-shell-markdown--item (line)
  "(INDENT MARKER TEXT CONTENT HANG) when LINE starts a list item, else nil.
CONTENT is the source column of TEXT, HANG its column once rendered."
  (when (and (not (string-match-p t3-shell-markdown--rule-regexp line))
             (string-match "\\`\\([ \t]*\\)\\([-*+]\\|[0-9]+[.)]\\)\\([ \t]+\\)\\(.*\\)\\'" line))
    (let* ((indent (match-string 1 line)) (marker (match-string 2 line)) (text (match-string 4 line))
           (gap (length (match-string 3 line)))
           (end (+ (t3-shell-markdown--columns indent) (length marker))))
      (list indent marker text (+ end (if (> gap 4) 1 gap)) (+ end 1)))))

(defun t3-shell-markdown--open-items (items line after-blank)
  "The list items open at LINE, innermost first, given ITEMS open before it.
Each is (CONTENT . HANG), see `t3-shell-markdown--item'.  AFTER-BLANK is
non-nil when a blank line precedes LINE: only then does text left of an
item's own end it."
  (if (string-blank-p line) items
    (let* ((item (t3-shell-markdown--item line))
           (column (t3-shell-markdown--columns line))
           (outer (if (or item after-blank)
                      (seq-drop-while (lambda (open) (> (car open) column)) items)
                    items)))
      (if item (cons (cons (nth 3 item) (nth 4 item)) outer) outer))))

(defun t3-shell-markdown--indented (line items)
  "(COLUMNS . OPEN) when LINE, which continues no paragraph, starts indented code.
COLUMNS come off each of its lines; OPEN are those of the list ITEMS open
before LINE that hold it.  In a list, a deep item stays an item."
  (unless (string-blank-p line)
    (let* ((column (t3-shell-markdown--columns line))
           (open (seq-drop-while (lambda (open) (> (car open) column)) items))
           (from (+ 4 (or (caar open) 0))))
      (and (>= column from)
           (not (and items (t3-shell-markdown--item line)))
           (cons from open)))))

(defun t3-shell-markdown--fence (line &optional items)
  "(INDENT FENCE LANGUAGE CONTENT HANG ITEM) when LINE opens a code fence.
ITEMS are the list items open at LINE.  Inside one the fence may be indented
to any depth, or follow the marker on the item's own line, ITEM.  INDENT
columns come off each code line; CONTENT and HANG are the item's, or 0.
A backtick fence's info string may not contain a backtick."
  (let* ((item (t3-shell-markdown--item line))
         (text (if item (nth 2 item) line))
         (indent (if item (nth 3 item) (t3-shell-markdown--columns line))))
    (when (and (or item items (<= indent 3))
               (string-match "\\`[ \t]*\\(```+\\|~~~+\\)[ \t]*\\(.*\\)\\'" text)
               (not (and (eq (aref (match-string 1 text) 0) ?`) (string-search "`" (match-string 2 text)))))
      (let ((fence (match-string 1 text)) (info (match-string 2 text))
            (open (seq-find (lambda (open) (<= (car open) indent)) items '(0 . 0))))
        (list indent fence (car (split-string info "[ \t]+" t)) (car open) (cdr open) item)))))

(defun t3-shell-markdown--fence-close-p (open line)
  "Non-nil when LINE closes the block OPEN, from `t3-shell-markdown--fence'."
  (let ((fence (nth 1 open)))
    (and (string-match-p (format "\\`[ \t]*%s\\{%d,\\}[ \t]*\\'" (regexp-quote (substring fence 0 1)) (length fence))
                         line)
         (<= (t3-shell-markdown--columns line) (+ (nth 3 open) 3)))))

(defconst t3-shell-markdown--definition-regexp
  (rx bos (repeat 0 3 " ") "["
      (group (not (any "^" "]" "\n")) (* (or (seq "\\" nonl) (not (any "]\\\n")))))
      "]:" (* (any " \t"))
      (or (seq "<" (group-n 2 (* (not (any "<>\n")))) ">") (group-n 3 (not (any " \t<")) (* (not (any " \t")))))
      (or (seq (* (any " \t")) eos) (seq (+ (any " \t")) (any "\"'(") (* nonl))))
  "A reference link definition line.")

(defconst t3-shell-markdown--footnote-regexp
  (rx bos (repeat 0 3 " ") "[^" (group (+ (not (any "]" space)))) "]:" (* (any " \t")) (group (* nonl)))
  "A footnote definition line.")

(defun t3-shell-markdown--definitions-of (lines &optional state)
  "(LINKS FOOTNOTES SKIP STATES) for LINES outside fenced code.
LINKS maps folded labels to destinations (first wins), FOOTNOTES lists folded
footnote labels, SKIP the indexes of definition lines, which render as nothing.
A link definition cannot interrupt a paragraph.  STATES has the state before
each line, last first; pass one as STATE to go on from its line."
  (pcase-let ((`(,i ,fence ,previous-blank ,after-blank ,items ,links ,footnotes ,skip)
               (or state '(0 nil t t nil nil nil nil)))
              (closed nil) (states '()))
    (dolist (line lines)
      (push (list i fence previous-blank after-blank items links footnotes skip) states)
      (unless fence
        (setq items (t3-shell-markdown--open-items items line after-blank)
              after-blank (string-blank-p line)))
      (cond
       (fence (when (t3-shell-markdown--fence-close-p fence line) (setq fence nil closed t)))
       ((setq fence (t3-shell-markdown--fence line items)))
       ((string-match t3-shell-markdown--footnote-regexp line)
        (cl-pushnew (downcase (match-string 1 line)) footnotes :test #'equal))
       ((and previous-blank (string-match t3-shell-markdown--definition-regexp line))
        (let ((key (t3-shell-markdown--label-key (match-string 1 line))))
          (unless (or (string-empty-p key) (assoc key links))
            (push (cons key (t3-shell-markdown--decode-entities
                             (or (match-string 2 line) (match-string 3 line)))) links))
          (push i skip))))
      (setq previous-blank (or closed (string-blank-p line) (memq i skip)
                               (string-match-p "\\` \\{0,3\\}#\\{1,6\\}\\(?:[ \t]\\|\\'\\)" line)))
      (setq closed nil)
      (cl-incf i))
    (list (reverse links) footnotes skip states)))

(defun t3-shell-markdown--heading-slug (text)
  "Stock githubHeadingSlug for heading TEXT."
  (string-replace
   " " "-"
   (apply #'string
          (seq-filter (lambda (char)
                        (or (memq char '(?\s ?-))
                            (memq (get-char-code-property char 'general-category)
                                  '(Lu Ll Lt Lm Lo Mn Mc Me Nd Nl No Pc))))
                      (downcase (string-trim text))))))

(defvar t3-shell-markdown-details-function nil
  "Function of block path, summary, body and open flag for details sections.")

(defvar t3-shell-markdown--parents nil
  "Enclosing block line numbers, innermost first.")

(defun t3-shell-markdown--nested (text index indent)
  "Render TEXT inside block INDEX, reserving INDENT columns."
  (let ((t3-shell-markdown--parents (cons index t3-shell-markdown--parents))
        (t3-shell-markdown-table-width (and t3-shell-markdown-table-width
                                            (max 1 (- t3-shell-markdown-table-width indent)))))
    (t3-shell-markdown--render text)))

(defconst t3-shell-markdown--details-start
  (rx bos (* blank) "<details" (group (? (+ blank) "open")) ">" (group (* nonl))))

(defun t3-shell-markdown--details (first rest index)
  "Read a details block from FIRST and REST at INDEX.
Return (RENDERED . CONSUMED) or nil for incomplete streamed markup."
  (when (string-match t3-shell-markdown--details-start first)
    (let ((open (not (string-empty-p (match-string 1 first))))
          (line (match-string 2 first)) (depth 1) (consumed 0) (after-blank t) items fence body)
      (while (and line (> depth 0))
        (unless fence
          (setq items (t3-shell-markdown--open-items items line after-blank)
                after-blank (string-blank-p line)))
        (cond
         (fence (when (t3-shell-markdown--fence-close-p fence line) (setq fence nil)))
         ((setq fence (t3-shell-markdown--fence line items)))
         (t
          (when (string-match-p t3-shell-markdown--details-start line) (cl-incf depth))
          (when (and (string-match (rx "</details>" (* blank) eos) line)
                     (zerop (cl-decf depth)))
            (setq line (substring line 0 (match-beginning 0))))))
        (push line body)
        (when (> depth 0) (setq line (pop rest)) (cl-incf consumed)))
      (when (zerop depth)
        (let* ((text (string-trim (string-join (nreverse body) "\n")))
               (summary (if (string-match (rx bos "<summary>" (group (*? anychar)) "</summary>") text)
                            (prog1 (match-string 1 text) (setq text (string-trim (substring text (match-end 0)))))
                          "Details"))
               (rendered (t3-shell-markdown--nested text index 4))
               (label (t3-shell-markdown-inline summary)))
          (cons (if t3-shell-markdown-details-function
                    (funcall t3-shell-markdown-details-function
                             (cons index t3-shell-markdown--parents) label rendered open)
                  (concat label "\n" rendered))
                consumed))))))

(defconst t3-shell-markdown--quote-prefix (rx bos (* blank) ">" (? blank)))

(defun t3-shell-markdown--list-item (indent marker text)
  "A rendered list item: INDENT, MARKER and TEXT, which may span lines.
Wrapped lines hang under TEXT through `wrap-prefix', a display property."
  (let* ((item (concat indent marker " " text))
         (first (or (string-search "\n" item) (length item))))
    (put-text-property 0 (length item) 't3-shell-markdown-list t item)
    (put-text-property 0 first 'wrap-prefix (make-string (string-width (concat indent marker " ")) ?\s) item)
    (while (< first (length item))
      (let ((end (or (string-search "\n" item (1+ first)) (length item))))
        (string-match "[ \t]*" item (1+ first))
        (put-text-property first end 'wrap-prefix (substring-no-properties item (1+ first) (match-end 0)) item)
        (setq first end)))
    (concat item "\n")))

(defun t3-shell-markdown--bullet (items marker)
  "The bullet or number for the innermost of the open list ITEMS, with MARKER."
  (propertize (if (member marker '("-" "*" "+"))
                  (nth (mod (1- (length items)) 3) '("•" "◦" "▪"))
                marker)
              'face 't3-shell-markdown-bullet))

(defun t3-shell-markdown--hang (chunk columns)
  "Show the rendered block CHUNK COLUMNS further in; its text stays flush left."
  (when (> columns 0)
    (let ((prefix (make-string columns ?\s)))
      (add-text-properties 0 (length chunk) (list 'line-prefix prefix 'wrap-prefix prefix) chunk)))
  chunk)

(defun t3-shell-markdown--block-kind (chunk)
  "The kind of rendered block CHUNK: `code', `table', `list' or `prose'.
A code block's final newline carries its code; a quote or fold around one
ends in a newline of its own."
  (cond ((get-text-property (1- (length chunk)) 't3-shell-code chunk) 'code)
        ((get-text-property 0 't3-shell-table chunk) 'table)
        ((get-text-property 0 't3-shell-markdown-list chunk) 'list)
        (t 'prose)))

(cl-defstruct (t3-shell-markdown--checkpoint (:constructor t3-shell-markdown--checkpoint-make)
                                             (:copier nil))
  "Where rendering can go on once text is added after TEXT, the source so far.
OUT holds the rendered chunks, newest first; the other slots are the state
of `t3-shell-markdown--render-lines' there.  SCAN is that of
`t3-shell-markdown--definitions-of'."
  text index items after-blank out blank kind slugs slug-counts groups scan notes)

(defvar t3-shell-markdown-state 'unused
  "What the last render of a growing text left for its next one.
Bind it to the value `t3-shell-markdown-render' left it at, or to nil at
first, around a render of the same text with more after it: only the part
that can have changed is rendered again.  The value is (CHECKPOINT LINKS
FOOTNOTES GROUPS): the last three are what the whole text defined.")

(defvar t3-shell-markdown-doc-id nil
  "Names the text being rendered, when it is rendered again as it grows.
It tells the parts of one text apart from those of others for fragment links.")

(defun t3-shell-markdown--same-labels-p (checkpoint used groups)
  "Non-nil when files before CHECKPOINT look the same with GROUPS as with USED.
A file's label names its folder only when another file has its basename."
  (seq-every-p (lambda (group)
                 (let ((before (cdr (assoc (car group) used))) (now (cdr (assoc (car group) groups))))
                   (or (not (or (cdr before) (cdr now)))
                       (seq-set-equal-p before now))))
               (t3-shell-markdown--checkpoint-groups checkpoint)))

(defun t3-shell-markdown-render (text)
  "Render Markdown TEXT into a propertized string ending in a newline.
Headings and footnotes carry `t3-shell-markdown-anchor' for fragment links;
the whole result carries one `t3-shell-markdown-doc' value.  To render a
growing text, see `t3-shell-markdown-state'."
  (let* ((text (or text ""))
         (t3-shell-markdown--whole-width t3-shell-markdown-table-width)
         (previous (and (consp t3-shell-markdown-state) t3-shell-markdown-state))
         (from (and (car previous)
                    (string-prefix-p (t3-shell-markdown--checkpoint-text (car previous)) text)
                    (car previous))))
    (if (not (listp t3-shell-markdown-notes))
        (or (and from (t3-shell-markdown--render-document text from previous))
            (t3-shell-markdown--render-document text nil nil))
      (let (rendered notes)
        ;; The notes of this text alone are what its checkpoint must keep.
        (let ((t3-shell-markdown-notes nil))
          (setq rendered (or (and from (t3-shell-markdown--render-document text from previous))
                             (t3-shell-markdown--render-document text nil nil))
                notes t3-shell-markdown-notes))
        (setq t3-shell-markdown-notes (append notes t3-shell-markdown-notes))
        rendered))))

(defun t3-shell-markdown--render-document (text from previous)
  "Render TEXT, going on after checkpoint FROM of the render PREVIOUS, or nil.
Return nil when what follows FROM changes how the text before it looks."
  (let* ((start (if from (length (t3-shell-markdown--checkpoint-text from)) 0))
         (lines (split-string (if from (substring text start) text) "\r\n?\\|\n"))
         (definitions (t3-shell-markdown--definitions-of lines (and from (t3-shell-markdown--checkpoint-scan from))))
         (t3-shell-markdown--file-groups (list (and from (t3-shell-markdown--checkpoint-groups from)))))
    (when (or (null from)
              (and (equal (nth 0 definitions) (nth 1 previous)) (equal (nth 1 definitions) (nth 2 previous))))
      (pcase-let ((`(,rendered . ,checkpoint) (t3-shell-markdown--render-lines lines definitions from)))
        (when (or (null from)
                  (t3-shell-markdown--same-labels-p from (nth 3 previous) (car t3-shell-markdown--file-groups)))
          ;; Only ambiguous labels require a second layout pass (including table widths).
          (when (seq-some #'cddr (car t3-shell-markdown--file-groups))
            (let ((groups (and checkpoint (t3-shell-markdown--checkpoint-groups checkpoint)))
                  (again (t3-shell-markdown--render-lines lines definitions from)))
              (setq rendered (car again) checkpoint (cdr again))
              (when checkpoint (setf (t3-shell-markdown--checkpoint-groups checkpoint) groups))))
          (unless (eq t3-shell-markdown-state 'unused)
            (setq t3-shell-markdown-state
                  (and (not (string-search "\r" text))
                       (progn
                         (when checkpoint (t3-shell-markdown--settle checkpoint from text lines definitions))
                         (list (or checkpoint from) (nth 0 definitions) (nth 1 definitions)
                               (car t3-shell-markdown--file-groups))))))
          rendered)))))

(defun t3-shell-markdown--settle (checkpoint from text lines definitions)
  "Complete CHECKPOINT, reached in LINES of TEXT after checkpoint FROM.
DEFINITIONS are those of LINES."
  (let* ((first (if from (t3-shell-markdown--checkpoint-index from) 0))
         (count (- (t3-shell-markdown--checkpoint-index checkpoint) first))
         (length (if from (length (t3-shell-markdown--checkpoint-text from)) 0)))
    (dolist (line (take count lines)) (cl-incf length (1+ (length line))))
    (setf (t3-shell-markdown--checkpoint-text checkpoint) (substring text 0 length)
          (t3-shell-markdown--checkpoint-scan checkpoint)
          (nth (- (length lines) count 1) (nth 3 definitions)))))

(defun t3-shell-markdown--render (text)
  "Render TEXT, a part of the document being rendered."
  (let ((lines (split-string text "\r\n?\\|\n")))
    (car (t3-shell-markdown--render-lines lines (t3-shell-markdown--definitions-of lines)))))

(defun t3-shell-markdown--render-lines (lines definitions &optional from)
  "Render LINES, which have DEFINITIONS, going on from checkpoint FROM.
Return (STRING . CHECKPOINT); CHECKPOINT is the last place in LINES that
text added after them leaves as it is, or nil.

Exactly one blank line separates a list, table or code block from another
block, and there are never two in a row.  Like agent-shell, prose next to
prose or headings keeps the source's spacing."
  (let* (;; Definitions are document-wide: a nested block also sees its parents'.
         (t3-shell-markdown--definitions
          (append (nth 0 definitions) (and t3-shell-markdown--parents t3-shell-markdown--definitions)))
         (t3-shell-markdown--footnotes
          (append (nth 1 definitions) (and t3-shell-markdown--parents t3-shell-markdown--footnotes)))
         (skip (nth 2 definitions))
         (t3-shell-markdown--raw-html t)
         (doc (list 'doc t3-shell-markdown-doc-id))
         (newline (propertize "\n" 't3-shell-markdown-doc doc))
         (slugs (if from (t3-shell-markdown--checkpoint-slugs from)
                  (if t3-shell-markdown--footnotes (list "footnote-label") nil)))
         (slug-counts (and from (t3-shell-markdown--checkpoint-slug-counts from)))
         (index (if from (1- (t3-shell-markdown--checkpoint-index from)) -1))
         (after-blank (if from (t3-shell-markdown--checkpoint-after-blank from) t))
         (items (and from (t3-shell-markdown--checkpoint-items from)))
         (out (and from (t3-shell-markdown--checkpoint-out from)))
         ;; Whether OUT ends in a blank line, and the kind of its last block.
         (blank (if from (t3-shell-markdown--checkpoint-blank from) t))
         (previous (and from (t3-shell-markdown--checkpoint-kind from)))
         (settled (null t3-shell-markdown--parents))
         fence checkpoint
         (para '())
         note       ; non-nil while indented lines continue a footnote
         para-item) ; the (INDENT BULLET) of a paragraph that is a list item
    (when (and (null t3-shell-markdown--parents) (listp t3-shell-markdown-notes))
      (setq t3-shell-markdown-notes (and from (t3-shell-markdown--checkpoint-notes from))))
    (cl-labels ((add-blank ()
                  (unless blank (push newline out) (setq blank t)))
                (add (chunk)
                  (let ((kind (t3-shell-markdown--block-kind chunk)))
                    (when (and previous (or (not (eq kind previous)) (memq kind '(code table)))) (add-blank))
                    (put-text-property 0 (length chunk) 't3-shell-markdown-doc doc chunk)
                    (push chunk out)
                    (setq previous kind blank nil)))
                (settle (index items after-blank)
                  ;; Line INDEX is whole and starts a block, so all before it is done.
                  (when (and settled lines)
                    (setq checkpoint (t3-shell-markdown--checkpoint-make
                                      :index index :items items :after-blank after-blank :out out :blank blank
                                      :kind previous :slugs slugs :slug-counts slug-counts
                                      :groups (car t3-shell-markdown--file-groups)
                                      :notes t3-shell-markdown-notes))))
                (flush ()
                  ;; The next block still needs its captures after inline rendering.
                  (save-match-data
                    (when para
                      (let ((text (t3-shell-markdown-inline (string-join (nreverse para) "\n"))))
                        (add (if para-item
                                 (t3-shell-markdown--list-item (car para-item) (cadr para-item) text)
                               (concat text "\n"))))
                      (setq para nil para-item nil))))
                (heading (text level)
                  (let* ((face (pcase level (1 't3-shell-markdown-h1) (2 't3-shell-markdown-h2) (_ 't3-shell-markdown-h3)))
                         (heading (t3-shell-markdown-inline text face))
                         (slug (t3-shell-markdown--heading-slug (substring-no-properties heading))))
                    (unless (string-empty-p slug)
                      (put-text-property 0 (length heading) 't3-shell-markdown-anchor (anchor slug) heading))
                    (add (concat heading "\n"))))
                (anchor (slug)
                  (let ((count (or (cdr (assoc slug slug-counts)) 0)) (id slug))
                    (while (member id slugs) (setq id (format "%s-%d" slug (cl-incf count))))
                    (push (cons slug count) slug-counts)
                    (push id slugs)
                    id)))
      (while lines
        (let* ((line (pop lines)) (items-before items) (blank-before after-blank) details item
               ;; A footnote goes on with the indented lines after it.
               (_ (when (and note (not (string-blank-p line)) (< (t3-shell-markdown--columns line) 4)) (setq note nil)))
               (code-here (and (not note) (t3-shell-markdown--indented line items)))
               (indented (and (not para) code-here)))
          (cl-incf index)
          (unless (or para note) (settle index items after-blank))
          (setq items (t3-shell-markdown--open-items items line after-blank)
                after-blank (string-blank-p line))
          (cond
           ((memq index skip) (flush))
           ;; Fenced code: runs to the closing fence, or to the end while streaming.
           ((setq fence (t3-shell-markdown--fence line items))
            (flush)
            (pcase-let ((`(,indent ,_ ,language ,_ ,hang ,item) fence) (code '()) (closed nil))
              (while (and lines (not (t3-shell-markdown--fence-close-p fence (car lines))))
                (cl-incf index)
                (push (t3-shell-markdown--dedent (pop lines) indent) code))
              (when lines (pop lines) (cl-incf index) (setq closed t))
              (let ((block (t3-shell-markdown--hang
                            (t3-shell-markdown--code-block language (nreverse code) closed) hang)))
                ;; A block on the item's own line: its language label is the item's text.
                (when item
                  (setq block (concat (string-remove-suffix
                                       "\n" (t3-shell-markdown--list-item
                                             (nth 0 item) (t3-shell-markdown--bullet items (nth 1 item)) ""))
                                      (unless language "\n")
                                      block))
                  (when language (remove-text-properties 0 (string-search "\n" block) '(line-prefix nil) block)))
                (add block))))
           (indented
            (let ((code (list (t3-shell-markdown--dedent line (car indented)))) (blanks 0) next)
              (setq items (cdr indented))
              ;; Blank lines belong to it when more of it follows.
              (while (progn (setq next (nth blanks lines)) (and next (string-blank-p next))) (cl-incf blanks))
              (while (and next (>= (t3-shell-markdown--columns next) (car indented)))
                (dotimes (_ (1+ blanks))
                  (push (t3-shell-markdown--dedent (pop lines) (car indented)) code)
                  (cl-incf index))
                (setq blanks 0)
                (while (progn (setq next (nth blanks lines)) (and next (string-blank-p next))) (cl-incf blanks)))
              ;; Text still to come may go on with it.
              (unless next (setq settled nil))
              (add (t3-shell-markdown--hang (t3-shell-markdown--code-block nil (nreverse code)) (or (cdar items) 0)))))
           ((and (< (length t3-shell-markdown--parents) 16)
                 (or (setq details (t3-shell-markdown--details line lines index))
                     ;; One still without its end may take in all that follows.
                     (when (string-match-p t3-shell-markdown--details-start line) (setq settled nil))))
            (flush)
            (cl-incf index (cdr details))
            (setq lines (nthcdr (cdr details) lines))
            (add (car details)))
           ((and (< (length t3-shell-markdown--parents) 16)
                 (string-match t3-shell-markdown--quote-prefix line))
            (flush)
            (let ((start index) (quoted (list (substring line (match-end 0)))))
              (while (and lines (string-match t3-shell-markdown--quote-prefix (car lines)))
                (push (substring (pop lines) (match-end 0)) quoted)
                (cl-incf index))
              (let* ((body (t3-shell-markdown--nested (string-join (nreverse quoted) "\n") start 2))
                     (prefix (propertize "▎ " 'face '((:slant normal) t3-shell-markdown-quote))))
                (add-face-text-property 0 (length body) 't3-shell-markdown-quote t body)
                (t3-shell-markdown--shift-tables body (string-width prefix))
                (add (concat prefix (string-replace "\n" (concat "\n" prefix) (string-remove-suffix "\n" body)) "\n")))))
           ;; Table: a header row followed by a separator row.
           ((and (string-match-p "|" line) lines (t3-shell-markdown--separator-p (car lines))
                 (= (length (t3-shell-markdown--split-row line))
                    (length (t3-shell-markdown--split-row (car lines)))))
            (flush)
            (let ((rows (list (pop lines) line)))
              (cl-incf index)
              (while (and lines (string-match-p "|" (car lines)) (not (string-blank-p (car lines))))
                (push (pop lines) rows)
                (cl-incf index))
              (let* ((column (t3-shell-markdown--columns line))
                     (hang (cdr (seq-find (lambda (open) (<= (car open) column)) items '(0 . 0))))
                     (t3-shell-markdown-table-width (and t3-shell-markdown-table-width
                                                         (max 1 (- t3-shell-markdown-table-width hang)))))
                (add (t3-shell-markdown--hang (t3-shell-markdown--table (nreverse rows)) hang)))))
           ((string-match (rx bos (repeat 0 3 " ") (group (repeat 1 6 "#"))
                              (+ blank) (group (*? nonl)) (? (+ blank) (+ "#")) (* blank) eos)
                          line)
            (flush)
            (heading (match-string 2 line) (length (match-string 1 line))))
           ;; A line of `=' makes the paragraph above it a heading.
           ((and para (not para-item) (string-match-p "\\`=+[ \t]*\\'" line))
            (let ((text (string-join (nreverse para) "\n")))
              (setq para nil)
              (heading text 1)))
           ((string-match t3-shell-markdown--footnote-regexp line)
            (flush)
            (let* ((label (match-string 1 line))
                   (text (t3-shell-markdown-inline (match-string 2 line)))
                   (mark (apply #'propertize (format "[%s]" label)
                                't3-shell-markdown-anchor (concat "fn-" (downcase label))
                                (t3-shell-markdown--link-props (concat "#fnref-" (downcase label))))))
              (add (concat mark ": " text "\n")))
            (setq note t))
           ((string-match-p t3-shell-markdown--rule-regexp line)
            (flush)
            (add (propertize (concat (make-string 40 ?─) "\n") 'face 't3-shell-markdown-rule)))
           ((setq item (t3-shell-markdown--item line))
            (when para
              (flush)
              ;; Read on from here, without the paragraph, it could look like code.
              (unless (or note code-here) (settle index items-before blank-before)))
            (pcase-let ((`(,indent ,marker ,text) item) (task nil))
              (when (and (memq (aref marker 0) '(?- ?* ?+)) (string-match "\\`\\[\\([ xX]\\)\\][ \t]+" text))
                (setq task (if (equal (match-string 1 text) " ") "☐" "☑") text (substring text (match-end 0))))
              (setq para (list text)
                    para-item (list indent (t3-shell-markdown--bullet items (or task marker))))))
           ((string-blank-p line)
            (flush)
            (add-blank))
           (t
            ;; Only indented lines continue a list item.
            (when (and para-item (not (string-match-p "\\`[ \t]" line))) (flush))
            (push line para)))))
      (flush))
    (when checkpoint
      ;; Join what is done, once; the result shares it.
      (setf (t3-shell-markdown--checkpoint-out checkpoint)
            (let ((done (t3-shell-markdown--checkpoint-out checkpoint)))
              (setq out (take (- (length out) (length done)) out))
              (setq done (list (apply #'concat (reverse done))))
              (setq out (append out done))
              done)))
    (let ((result (apply #'concat (reverse out))))
      (cons (if (string-suffix-p "\n\n" result) (substring result 0 -1) result)
            checkpoint))))

;;;; Following links

(defun t3-shell-markdown-follow-link (&optional event)
  "Follow the rendered link at point or at mouse EVENT.
A fragment (#id) moves to that heading or footnote; other links go to
`t3-shell-markdown-link-function'."
  (interactive (list last-nonmenu-event))
  (when (mouse-event-p event)
    (select-window (posn-window (event-start event)))
    (goto-char (posn-point (event-start event))))
  (let ((dest (get-text-property (point) 't3-shell-link)))
    (unless dest (user-error "No link here"))
    (if (string-prefix-p "#" dest) (t3-shell-markdown-goto-fragment dest (point))
      (t3-shell-markdown-follow-destination dest))))

(defun t3-shell-markdown-follow-destination (dest)
  "Open link DEST as this buffer does."
  (if t3-shell-markdown-link-function (funcall t3-shell-markdown-link-function dest)
    (t3-shell-markdown-open-destination dest default-directory)))

(defun t3-shell-markdown-goto-fragment (href pos)
  "Move to the target of fragment HREF.
Look first in the message rendered at POS. Stock strips `user-content-' and
scrolls to the id (handleMarkdownFragmentClick)."
  (let* ((id (substring href 1))
         (id (or (ignore-errors (decode-coding-string (url-unhex-string id) 'utf-8)) id))
         (id (progn (while (string-prefix-p "user-content-" id) (setq id (substring id 13))) id))
         (doc (get-text-property pos 't3-shell-markdown-doc))
         (find (lambda (same-doc)
                 (let ((p (point-min)) found)
                   (while (and (not found) p (< p (point-max)))
                     (if (and (equal id (get-text-property p 't3-shell-markdown-anchor))
                              (or (not same-doc)
                                  (let ((other (get-text-property p 't3-shell-markdown-doc)))
                                    (if (cadr doc) (equal doc other) (eq doc other)))))
                         (setq found p)
                       (setq p (next-single-property-change p 't3-shell-markdown-anchor))))
                   found)))
         (target (or (and doc (funcall find t)) (funcall find nil))))
    (if (not target)
        (message "No %s in this transcript" href)
      (push-mark nil t)
      (goto-char target)
      (when-let* ((window (get-buffer-window)))
        (set-window-point window target)))))

(defun t3-shell-markdown-file-position (dest &optional with-suffix)
  "(PATH LINE COLUMN END-LINE) for file link DEST, or nil when DEST is no file link.
Positions come from `:LINE[:COLUMN]', `:LINE-END' or `#LLINE[CCOL][-LEND]';
editor URLs (vscode://file/...) give their path; percent escapes are decoded.
With WITH-SUFFIX, append the original position suffix, including any end column."
  (let ((dest (or (when-let* ((path (t3-shell-markdown--editor-file-path dest))) path)
                  (and (string-match "\\`file://\\(.*\\)\\'" dest) (match-string 1 dest))
                  dest)))
    (when (string-match (rx bos (group (*? anychar))
                            (? (or (seq ":" (group-n 2 (+ digit)) (? (or (seq ":" (group-n 3 (+ digit)))
                                                                         (seq "-" (group-n 4 (+ digit))))))
                                   (seq "#L" (group-n 2 (+ digit)) (? "C" (group-n 3 (+ digit)))
                                        (? "-L" (group-n 4 (+ digit)) (? "C" (+ digit))))))
                            eos)
                        dest)
      (let* ((numbers (mapcar (lambda (n) (and (match-string n dest) (string-to-number (match-string n dest)))) '(2 3 4)))
             (path (match-string 1 dest))
             (suffix (and with-suffix (substring dest (match-end 1)))))
        (cons (decode-coding-string (url-unhex-string path) 'utf-8)
              (if with-suffix (append numbers (list suffix)) numbers))))))

(defun t3-shell-markdown--workspace-file-link-p (dest path)
  "Non-nil if file link DEST names a decoded workspace-relative PATH.
Match the helper's mention bounds using both hosts' path syntax, without
consulting the Emacs host's file system."
  (let ((case-fold-search t))
    (and (stringp path)
         (<= (length path) 2048)
         ;; The helper counts JavaScript string length in UTF-16 code units.
         (<= (length (encode-coding-string path 'utf-16le)) (* 2 2048))
         (string-match-p "[^[:space:]]" path)
         (not (string-match-p "[[:cntrl:]]" path))
         ;; The file parser strips file:// authorities and numeric :line
         ;; suffixes, so a file URI or drive prefix must also be tested raw.
         (not (string-match-p "\\`\\(?:file:\\|[a-z]:\\)" dest))
         (not (string-match-p "\\`\\(?:[~/\\\\]\\|[a-z][a-z0-9+.-]*:\\)" path))
         (not (member ".." (split-string path "[/\\\\]+"))))))

(defun t3-shell-markdown--safe-remote-file-dest-p (dest)
  "Non-nil if remote link DEST is a safe plain path or empty-host file URL."
  (let ((case-fold-search t))
    (and (stringp dest)
         (if (string-match-p "\\`file:" dest)
             (string-match-p "\\`file:///[^/]" dest)
           ;; Reject schemes (e.g. vscode://, custom:foo) while keeping C:/ and foo:12.
           (not (string-match-p "\\`[a-z][a-z0-9+.-]+:\\(?:[^0-9]\\|//\\|\\'\\)" dest))))))

(defun t3-shell-markdown--workspace-relative-path (path workspace &optional dest)
  "Return PATH relative to WORKSPACE if PATH is strictly inside it.
Validate POSIX and Windows drive roots without consulting the local
filesystem, returning nil for root collisions, UNC paths or `..' segments."
  (let ((case-fold-search t))
    (when (and (stringp path) (stringp workspace)
               (string-match-p "[^[:space:]]" workspace)
               (not (string-match-p "[[:cntrl:]]" path))
               (not (string-match-p "[[:cntrl:]]" workspace))
               (or (null dest) (t3-shell-markdown--safe-remote-file-dest-p dest))
               (not (string-match-p "\\`\\(?://\\|\\\\\\\\\\)" path))
               (not (string-match-p "\\`\\(?://\\|\\\\\\\\\\)" workspace)))
      (let* ((win-ws (string-match-p "\\`[a-z]:[\\/]" workspace))
             ;; For file:///C:/foo URLs, strip the leading slash before matching.
             (raw-path (if (and win-ws (stringp dest)
                                (string-match-p "\\`file:///[a-z]:" dest)
                                (string-prefix-p "/" path))
                           (substring path 1)
                         path)))
        (when (or win-ws (string-prefix-p "/" workspace))
          (let* ((ws-norm (if win-ws (subst-char-in-string ?\\ ?/ workspace) workspace))
                 (path-norm (if win-ws (subst-char-in-string ?\\ ?/ raw-path) raw-path)))
            (unless (string-match-p "\\`\\(?:/+\\|[a-z]:/+\\)\\'" ws-norm)
              (let* ((ws-clean (if (> (length ws-norm) (if win-ws 3 1))
                                   (replace-regexp-in-string "/+\\'" "" ws-norm)
                                 ws-norm))
                     (prefix (if (string-suffix-p "/" ws-clean) ws-clean (concat ws-clean "/"))))
                (when (and (if win-ws
                               (string-match-p "\\`[a-z]:/" path-norm)
                             (string-prefix-p "/" path-norm))
                           (not (member ".." (split-string ws-clean "[/\\\\]+")))
                           (not (member ".." (split-string path-norm "[/\\\\]+")))
                           (string-prefix-p prefix path-norm win-ws))
                  (let ((rel (substring path-norm (length prefix))))
                    (when (and (> (length rel) 0)
                               (t3-shell-markdown--workspace-file-link-p rel rel))
                      rel)))))))))))

(defun t3-shell-markdown--remote-host-path-p (dest path)
  "Non-nil if remote link DEST names a decoded PATH valid on the remote host.
Accept relative paths, single-slash POSIX paths, `~/' paths and drive paths;
reject UNC shares, non-local schemes and traversal segments."
  (let ((case-fold-search t))
    (and (stringp path)
         (<= (length path) 4096)
         (<= (length (encode-coding-string path 'utf-16le)) (* 2 4096))
         (string-match-p "[^[:space:]]" path)
         (not (string-match-p "[[:cntrl:]]" path))
         (t3-shell-markdown--safe-remote-file-dest-p dest)
         (not (string-match-p "\\`\\(?://\\|\\\\\\\\\\)" path))
         (not (member ".." (split-string path "[/\\\\]+")))
         (or (t3-shell-markdown--workspace-file-link-p dest path)
             (string-match-p "\\`\\(?:/[^/]\\|~[\\/]\\|[a-z]:[\\/]\\)" path)))))

;; Even asking whether a remote file exists makes TRAMP connect to its host.
(defun t3-shell-markdown--local-file (path directory)
  "PATH expanded in DIRECTORY; signal if it names another host than DIRECTORY."
  (let ((host (file-remote-p directory)) file)
    (if (or (and (file-remote-p path) (not (equal host (file-remote-p path))))
            (not (equal host (file-remote-p (setq file (expand-file-name path directory))))))
        (user-error "This link opens a file on another host: %s" path)
      file)))

(defun t3-shell-markdown-open-destination (dest directory &optional resolve-file unmapped workspace)
  "Open link DEST; relative file paths resolve against DIRECTORY.
If RESOLVE-FILE is non-nil, use it only for decoded workspace-relative
file names, stripping WORKSPACE when given for in-workspace absolute
paths.  Reject other targets instead of opening them elsewhere.  If
RESOLVE-FILE returns nil, call UNMAPPED with the relative path and its
original position suffix, without opening a file.  Web links use neither."
  (cond
   ((string-match-p "\\`\\(https?\\|mailto\\):" dest) (browse-url dest))
   ((or resolve-file (t3-shell-markdown--editor-file-path dest)
        (not (string-match-p "\\`[A-Za-z][A-Za-z0-9+.-]*:[^0-9]" dest))
        (string-prefix-p "file:" dest))
    (pcase-let* ((`(,path ,line ,column ,end ,suffix) (t3-shell-markdown-file-position dest t))
                 (rel (and resolve-file
                           (cond
                            ((t3-shell-markdown--workspace-file-link-p dest path) path)
                            (workspace (t3-shell-markdown--workspace-relative-path path workspace dest)))))
                 (file (if (not resolve-file) (t3-shell-markdown--local-file path directory)
                         (unless rel
                           (user-error "Remote file links must be relative to the T3 workspace"))
                         (funcall resolve-file rel))))
      (if (not file)
          (if unmapped (funcall unmapped (or rel path) suffix) (user-error "No file mapping for this link"))
        (unless (file-exists-p file) (user-error "No such file: %s" file))
        (find-file-other-window file)
        (when line
          (goto-char (point-min))
          (forward-line (1- line))
          (when column (move-to-column (1- column)))
          (when (and end (> end line)) (message "Lines %d–%d" line end))))))
   (t (browse-url dest))))

(declare-function url-unhex-string "url-util")
(autoload 'url-unhex-string "url-util")

(provide 't3-shell-markdown)
;;; t3-shell-markdown.el ends here
