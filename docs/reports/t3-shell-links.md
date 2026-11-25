# t3-shell-links: M5 links rows

This report **replaces** the previous `t3-shell-links.md`. That report described the first cut of the module, before this round. Its shared-file changes 1 (compose params hook), 2 (`C-c C-x l`), 4 (keys) and 5 (`pullRequestUrl`) have since landed in the shared files. This round adds the following:

- Clickable chips, reply cards and quote cards in sent prompts.
- Stock's link and file-link rules in `t3-shell-markdown.el`.
- Thread links shown as the thread's title.
- Org links and bookmarks.
- A second stock scenario, `shell-links-markdown`.
- Paired shots for both scenarios.

## Rows closed

| Row (docs/T3-SHELL-PARITY.md, M5) | Scenario / test | Shots | Proposed status |
| --- | --- | --- | --- |
| Copy link/message/transcript, quote, reply, paste references | shell-links, ERT | shell-links 01–03 | **done** |
| File links, Markdown link forms | shell-links-markdown, ERT | shell-links-markdown 01–02 | **done** |
| Org links and bookmarks | ERT, shell-links | — | **done-unpaired** (stock has no counterpart) |
| Cross-server links | shell-links | — | done-unpaired (unchanged) |
| Prompt links | shell-links | — | partial (unchanged: repository resolution and PR links need GitHub or the Codex model) |

### Copy, quote, reply, paste references (shell-links)

What the module does now:

- **Sent prompts show stock's cards.** `t3-shell-links-render-prompt` replaces `t3-shell-ui--context-chips` output for user prompts. Today it does this through an `:around` advice; patch A below replaces the advice with a hook.
  - **Thread reference:** a chip `@<thread title>` (stock ThreadContextChip shows the title). RET, mouse-1 and mouse-2 open the thread on its server.
  - **Response reference (reply):** a card `↩ Replying to: <preview>` at the head of the prompt (stock ResponseReplyCard; its aria-label is "Go to the response this replies to"). RET opens the thread and pages history in until the response shows.
  - **Assistant quote (`t3-citation://`):** a card `❝ …prefix **text** suffix…` plus the comment line, as stock's AssistantCitationEmbed does. RET opens the source, pages it in and lands on the quoted text.
  - **Other Markdown links** in the prompt (for example `[Open](file:2)`) are live links. Other Markdown in the prompt stays literal, because stock renders user text without Markdown.
- **copy-context now uses a file mention, as the old check did.** The scenario sends a mention prompt through the session `send` with `mentions`. After 13 seeded turns the prompt is outside the first history window. Copying it gives the text with a `mention` fragment (path and source message), and point does not move.
- **M-p:** patch B (shared `t3-shell.el`) keeps references on recall.

**Stock assertions** (`tests/stock/shell-links.el`, all on the real server):

- Copy-context of the paged mention prompt: the fragment kind is `mention`, the path is `mention fixture.txt`, the source messageId is set, and point is unchanged.
- Org link `t3-shell:THREAD?env=ENV&message=MSG` and bookmark `T3: links: give the token`. Each reopens the killed shell and lands on amber-01, which was paged out.
- The quote card shows; RET through `t3-shell-links-open-chip` pages in the source and lands on "amber-01 is the citation token". The cross-server quote takes its href from the card's `t3-shell-links-citation` property.
- The reply card reads `↩ Replying to: LINKS-ACK reply.` above `REPLY-BODY why?`. RET returns to the response.
- The thread chip `@links: give the token`: RET shows the source shell.
- A hosted thread link in a rendered reply reads as the thread's title. RET shows that shell, not the browser.
- All earlier checks still pass: transcript export, paste, prompt links, cross-server links and the disconnected-server errors.

**Shots** (`docs/screenshots/parity/shell-links/`), each pair checked by eye:

- **01-quote-card.** Agrees: the prompt "Reply with OK." over a quote card with amber-01 bold, truncated with "…". Differs: the web card is a grey bubble with amber-01 highlighted, while Emacs uses a dim line with a `❝` mark (small in the frame font).
- **02-reply-card.** The content agrees: the preview "LINKS-ACK reply." above "REPLY-BODY why?". Differs: Emacs prefixes "↩ Replying to:" because a terminal has no card outline, and the words come from stock's aria-label. This is deliberate.
- **03-thread-chip.** Agrees: "Reply only OK. Reference:" then a link-coloured chip reading the thread title. Differs: the web chip has a project badge ("PT"); Emacs shows `@` instead.

### File links and Markdown link forms (shell-links-markdown)

`t3-shell-markdown.el` now follows the old UI's verified scanner (`emacs-t3code.el` ~2999–3830), which ported stock's rules:

- Reference definitions (they render as nothing) and footnotes, which become `[n]` and link both ways with `fn-`/`fnref-` anchors.
- Heading slugs, deduplicated, and `#fragment` jumps within the same message.
- `www.` links, emails, autolinks, raw `<a href>` in assistant text, and GFM bare URLs. A bare URL stops at CJK punctuation and at a trailing `.` or an unbalanced `)`.
- Codex file citations, and editor URLs for vscode, cursor and vscodium. `zed:` and `javascript:` stay plain.
- Titled, escaped and nested-paren destinations, and code spans that close only at an exact backtick run.
- Fences that close only at a run as long as the opening one, with the same character.

Found files read as stock labels them, `name · Lline`, for example `x.txt · L2`. RET opens the file at its line and column; `:L-E` and `#L2-L3` ranges report "Lines 2–3".

An escaped `\<url>` is a literal `<` followed by a bare web URL, which stock still links. A T3 thread URL after `\<` stays plain.

New: `t3-shell-markdown-link-label-function`. `t3-shell-links` sets it so that every thread link (`t3-thread://v1|v2`, hosted `app.t3.codes/threads/…`, `t3code://threads/…`) reads as the target thread's title, as stock does. When the title is not known, the link keeps its label.

**Stock assertions** (`tests/stock/shell-links-markdown.el`; activations press RET with `browse-url` stubbed):

- **link-forms.** The reference, `www.`, email, footnote (jumps to "[1]: The note."), `#setup` jump, Codex citation (`x.txt · L2` opens `src/x.txt` line 2), `vscode://` (opens `notes.md` line 3), raw anchor and `localhost` URL all resolve. `zed://` stays plain, the URL ends at the fullwidth comma, and the definition renders as nothing.
- **file-links.** Inline `src/x.txt:2` and prose `<root>/notes.md:3` show as `x.txt · L2` and `notes.md · L3` and open their lines. `origin/main`, `/api/users.json` and a fenced path stay plain.
- **paged-titled-links**, on a worktree thread with 11 filler turns, reopened, with the reply paged back in:
  - Twelve titled, escaped, range and fence-neighbour file links open the **worktree** copy at line 2 and the right column.
  - Six web links reach the browser stub with exact URLs.
  - Seventeen literal forms stay plain.
  - The four thread links read "Titled link target", and each RET shows the target shell.
  - The paged prompt's file link and its `@mention fixture.txt` chip open the worktree files, and its code URL stays plain.

**Shots** (`docs/screenshots/parity/shell-links-markdown/`):

- **01-link-forms.** Agrees: the same links are live; the file chips read `x.txt · L2` and `notes.md · L3` (this pair found the label gap, now fixed); the fenced path is plain. Differs:
  - Stock puts footnotes at the bottom as "1. The note. ↩" with a superscript; Emacs renders `[1]` and `[1]: The note.` in place.
  - Web styles `zed` like a link, although stock's `isLocalEditorFileUrl` excludes zed and the old verified scenario kept it plain. Emacs keeps it plain.
- **02-titled-links.** Both are scrolled to the "Web links" area, and they agree line for line:
  - The web links, the `<` before angle-escaped, the code spans, and the four "Titled link target" thread links.
  - "Literal: <t3-thread://v1/literal-example>" with no backslash.
  - All fences and inline-tick literals.

  Differs: web adds globe, file and project-badge icons, and labels every fence "text"; Emacs labels only the fence with that info string.

### Org links and bookmarks (ERT, plus the stock check above)

- **`org-store-link`** in a shell stores `t3-shell:THREAD?env=ENVID[&message=MSG]`, described by the thread title. Following it opens the thread, connected server only, and goes to the message. If the server is gone, it fails with "T3 environment … is not connected".
- **Bookmarks.** `bookmark-set` records the thread, environment id, server URL and message. `t3-shell-links-bookmark-jump` (autoloaded) finds the environment by id, then by URL. If neither is connected, it fails with "Connect to the T3 server at URL first".
- **Unloading.** `unload-feature` removes the link type, the bookmark hook, the advice and the label function.

## Rows still open

- **Prompt links:** still partial. GitHub repository resolution and pull-request links need GitHub or the Codex model (listed as external).
- **Known limits:**
  - Footnotes render in place, not at the end of the message.
  - The thread chip has no project badge.
  - The `❝` mark is small in some fonts.
  - The HTML clipboard flavor is untested in a GUI frame.
  - Mouse clicks are untested; batch can't click, and RET runs the same command.
  - Side chats still drop references (`side-chat-create` ignores `threadReferences`).

## Shared-file patches

**A. `t3-shell-ui.el`: a hook for user-prompt chips, to replace the advice.**

```diff
@@ -461,6 +461,10 @@
          (propertize (concat "@" label) 'face 't3-shell-mention 'help-echo (format "%s reference" kind)))))
    text t t))
 
+(defvar t3-shell-ui-prompt-chips-function #'t3-shell-ui--context-chips
+  "Function of (TEXT RECORDS) showing a sent prompt's context references.
+`t3-shell-links' replaces it to make the chips and quote cards clickable.")
+
 (defconst t3-shell-ui-attachment-only-prompt
@@ -477,7 +481,7 @@
          (prompt (propertize "T3> " 'face 't3-shell-prompt))
-         (body (t3-shell-ui--context-chips
+         (body (funcall t3-shell-ui-prompt-chips-function
                 (propertize (string-trim-right text) 'face 't3-shell-user-input) records)))
```

Once A lands, I will make the matching change in `t3-shell-links.el`, my own file:
- Replace `(advice-add 't3-shell-ui--context-chips :around #'t3-shell-links--context-chips)` with `(setq t3-shell-ui-prompt-chips-function (lambda (text records) (t3-shell-links-render-prompt text records #'t3-shell-ui--context-chips)))`.
- In unload, reset the variable to `#'t3-shell-ui--context-chips`.

**B. `t3-shell.el`: M-p keeps references.** The input ring stores plain text, so a recalled prompt loses its records.

```diff
@@ -471,7 +471,8 @@
       (let* ((composition (t3-shell-compose-take))
              (text (plist-get composition :text)))
-        (unless (string-blank-p text) (ring-insert t3-shell--input-ring text))
+        ;; Keep the composition's text properties: M-p brings back its references and mentions.
+        (unless (string-blank-p text) (ring-insert t3-shell--input-ring (string-trim-right (plist-get composition :string))))
```

Test for `tests/t3-shell-links-unit.el`; I will add it once B lands. It fails without B and passes with it, both checked:

```elisp
(ert-deftest t3-shell-links-input-recall-keeps-references ()
  (t3-shell-links-unit--with-envs
    (let ((t3-shell-links-unit--answers
           '(("paste-thread-context" . (((text . "[Src](t3-context://v1/thread/c1)")
                                         (records ((kind . "thread") (contextId . "c1") (threadId . "t2") (environmentId . "e1")))))))))
      (with-current-buffer (t3-shell-links-unit--shell env "t1" (t3-shell-links-unit--projection))
        (kill-new "https://app.t3.codes/threads/e1/t2")
        (goto-char (point-max)) (insert "See ")
        (t3-shell-links-yank)
        (t3-shell-send-input)
        (setq requests nil)
        (t3-shell-previous-input 1)
        (t3-shell-send-input)
        (should (equal "t2" (alist-get 'threadId (aref (alist-get 'threadReferences (t3-shell-links-unit--request requests "send")) 0))))))))
```

**C. `t3-shell.el`: autoloads**, so that a bookmark or an Org link works before the module loads:

```diff
 (autoload 't3-shell-links-yank "t3-shell-links" nil t)
+(autoload 't3-shell-links-bookmark-jump "t3-shell-links")
+(with-eval-after-load 'ol
+  (org-link-set-parameters "t3-shell" :follow #'t3-shell-links-org-follow :store #'t3-shell-links-org-store))
+(autoload 't3-shell-links-org-follow "t3-shell-links")
+(autoload 't3-shell-links-org-store "t3-shell-links")
```

**D. `tests/t3-shell-unit.el`: an intended stock-parity change** (also sent to the coordinator). The committed test expected `README.md` in inline code to link and the label to stay `src/app`. Stock links inline code only when it has a slash or a `:LINE` (`inlineCodeFilePathCandidate`), and labels a found file `name · Lline`. With this patch the suite passes 30/30 (checked on a copy). The file now has 31 tests, and only this one fails without the patch.

```diff
@@ -237,8 +237,10 @@
 (ert-deftest t3-shell-markdown-file-references-link ()
   (let ((out (t3-shell-markdown-render "See `src/app.ts:12` and `make test` and `README.md`.")))
-    (should (equal "src/app.ts:12" (get-text-property (string-search "src/app" out) 't3-shell-link out)))
-    (should (equal "README.md" (get-text-property (string-search "README" out) 't3-shell-link out)))
+    ;; Stock labels a found file with its name and line, and links inline code only with a
+    ;; slash or a :LINE (inlineCodeFilePathCandidate).
+    (should (equal "src/app.ts:12" (get-text-property (string-search "app.ts · L12" out) 't3-shell-link out)))
+    (should-not (get-text-property (string-search "README" out) 't3-shell-link out))
     (should-not (get-text-property (string-search "make test" out) 't3-shell-link out))))
```

**E. `docs/T3-SHELL-PARITY.md`, M5 rows:**

```diff
-| Copy link/message/transcript, quote, reply, paste references | shell-links | — | partial | chips in sent prompts not clickable; no "Replying to" header |
+| Copy link/message/transcript, quote, reply, paste references | shell-links | 01–03 | done | reply/quote cards and thread chips open their target (RET, mouse); Emacs labels the reply card "↩ Replying to:"; chip has no project badge; M-p keeps references once the t3-shell.el ring patch lands |
-| File links, Markdown link forms | — | — | partial | ERT only |
+| File links, Markdown link forms | shell-links-markdown, ERT | 01–02 | done | stock link rules, `name · Lline` file labels, thread links read as the thread title; footnotes render in place, not at the end |
-| Org links and bookmarks | — | — | gap | |
+| Org links and bookmarks | ERT, shell-links | — | done-unpaired | `t3-shell:THREAD?env=ENV&message=MSG`; bookmark by env id, then server URL |
```

**F. Ports.** My servers used 38700–38731. `shell-links.setup.sh` now defaults the second server to 38720 and refuses ports outside 38700–38749. The fake Anthropic ports (399xx) come from the shared `fake-provider.sh`, not from my range.

## Commands run (final state)

Byte-compile, no output from either:

```
emacs -Q --batch -L . --eval '(setq byte-compile-warnings (quote (not docstrings)))' -f batch-byte-compile t3-shell-links.el; rm -f *.elc
emacs -Q --batch -L . --eval '(setq byte-compile-warnings (quote (not docstrings)))' -f batch-byte-compile t3-shell-markdown.el; rm -f *.elc
```

Unit tests, each run as `emacs -Q --batch -L . -l tests/X.el -f ert-run-tests-batch-and-exit`:

| Suite | Result |
| --- | --- |
| `t3-shell-links-unit` | **PASS** 30/30 |
| `t3-shell-markdown-unit` | **PASS** 7/7 (new file) |
| consult, lifecycle, projects, recall, resume, sidebar, switch, viewport | **PASS** |
| `t3-shell-stash-unit` | 1 unexpected in one run, then **PASS** 2/2 on re-run. That suite is another agent's untracked, in-progress module, so I did not investigate further. |
| `t3-shell-unit` | **FAIL** 30/31: `t3-shell-markdown-file-references-link`. Patch D fixes it. |

M-p ring test (`$SCRATCH/ring/ring-test.el`):
- Against the working tree: **FAIL**, as expected.
- With patch B applied to a copy of `t3-shell.el`: **PASS**.

Stock runs, each `T3_BIN=$SCRATCH/t3srv/node_modules/.bin/t3 tests/stock/run.sh NAME PORT`:

| Scenario | Port | Result | Note |
| --- | --- | --- | --- |
| shell-links | 38700–38703 | FAIL | development failures, all fixed: match data clobbered, chip on its own line, stale kill-ring, snapshot of the wrong buffer |
| shell-links | 38704, 38706 | PASS | 38706 with shots |
| shell-links | 38730 | FAIL | expected: thread links now read as their title; the scenario was updated |
| shell-links | 38731 | **PASS** | with `T3_SCREENS_DIR`; final shots |
| shell-links-markdown | 38710, 38711 | PASS | 38711 with shots; before the file-label change |
| shell-links-markdown | 38712 | **PASS** | after the label and thread-title changes |
| shell-links-markdown | 38713 | **PASS** | with shots, superseded by 38714 |
| shell-links-markdown | 38714 | **PASS** | with `T3_SCREENS_DIR`; final shots |

Fail checks:
- The new thread-title ERT failed before the implementation, and so did the escaped-angle expectation.
- The stock checks caught real bugs during development: the match-data clobbering and the missing labels.
- I did not repeat the earlier round's per-function no-op fail check for the new code.

`dist/` was not rebuilt.

## Files

Edited (mine):
- `t3-shell-links.el`
- `t3-shell-markdown.el`
- `tests/t3-shell-links-unit.el`
- `tests/stock/shell-links.el`
- `tests/stock/shell-links.setup.sh`

New:
- `tests/t3-shell-markdown-unit.el`
- `tests/stock/shell-links-markdown.el`
- `tests/stock/shell-links-markdown.setup.sh`
- `docs/screenshots/parity/shell-links/*.png`
- `docs/screenshots/parity/shell-links-markdown/*.png`
- this report
