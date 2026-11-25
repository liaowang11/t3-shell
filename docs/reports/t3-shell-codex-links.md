# T3 Shell: Codex import, repository prompt links, HTML paste

## What I built

No Elisp or helper changes were needed; the work is test scaffolding:

- **`fake-codex.mjs`**: answers stock's app-server probe (`initialize`, `account/read` apiKey, `model/list`, `skills/list`), so Codex turns ready with `fake-codex-main` (default) and `fake-codex-mini`. No turns.
- **`fake-provider.sh`**, opt-in: `FAKE_PROVIDER_CODEX_HOME=DIR` enables `codex` with that home; `FAKE_PROVIDER_CODEX_BIN=fake` uses the fake. Unset, nothing changes (`shell-import` passes).
- **`web-screens.mjs`**: `paste: [TEXT, HTML]` sends a synthetic `ClipboardEvent` to the emptied composer; `pasteResolved: true/false` fails the shot unless the chips are resolved/unresolved.
- **`shell-import-codex`**: imports a rollout transcript dated today; asserts a Codex thread with the native prompt and reply, and that a second import adds nothing. It passed with no binary (39760–39761); the fake binary only removes the web client's "Could not start Codex CLI" banner.
- **`shell-prompt-links`**: the project's origin is `github.com/acme/fixture`.
  - A provider-only link gives Claude's default (`claude-opus-5-5`), so the seed thread uses `claude-sonnet-5-5`.
  - Copy-with-context gives exactly `…&repo=acme%2Ffixture&provider=claudeAgent&model=claude-sonnet-5-5`; opening it drafts in the project on Sonnet, no notice.
  - `provider=codex&model=fake-codex-mini` drafts on that model; an unknown model falls back to `fake-codex-main` with stock's notice. No thread is created.
- **HTML paste, differs from the brief:** stock's composer drops `mention` records on paste (`useComposerContextImport`, `default: break`), so the prompt carries a **thread reference**. Emacs's text/html bytes equal the helper's (stock's) `<pre data-t3-context-fragment>`; in the web composer text alone leaves an unresolved chip, text plus HTML resolves it; `C-c M-y` keeps the record.

## Runs (all PASS)

```sh
T3_BIN=$S/t3srv/node_modules/.bin/t3 tests/stock/run.sh shell-import-codex 39764
T3_BIN=$S/t3srv/node_modules/.bin/t3 tests/stock/run.sh shell-prompt-links 39778
# shots: T3_SCREENS_DIR=$PWD/docs/screenshots/parity/NAME (ports 39762, 39779)
```

`shell-import` passes (39763); links ERT 31/31; new .el files compile clean.

## Screenshot pairs

- **`shell-import-codex/01`**: same history, settled. Open difference (not my file): the Emacs header shows stored `gpt-6-astra`, the web the catalog default.
- **`shell-prompt-links/01`, `02`**: `fixture` drafts on Sonnet 5.5 High / Fake Codex Mini Medium in both.
- **`03.t3`**: unresolved chip. **`04`**: web resolves the chip; Emacs input shows raw `[title](t3-context://…)` until sent (existing rendering).

## Changes to apply to files I don't own

```diff
 docs/T3-SHELL-PARITY.md
-| Prompt links | shell-links | — | partial | repository resolution and PR links external (Codex model, GitHub) |
+| Prompt links | shell-links, shell-prompt-links | prompt-links 01–02 | done | copy-with-context names repo/provider/model; repo= drafts in the matching project; Claude and Codex (fake-codex.mjs) hints, unknown-model notice; PR links external (GitHub) |
+| HTML clipboard paste into the stock web composer | shell-prompt-links | 03–04 | done | stock's `<pre data-t3-context-fragment>`; text only stays unresolved, text+HTML resolves the thread chip (web check needs T3_SCREENS_DIR) |
-| Import native sessions | shell-import | 01 | done | pair checked: same history; header says `settled` as stock's "Settled just now"; Codex import external |
+| Import native sessions | shell-import, shell-import-codex | 01, codex 01 | done | pair checked: same history; `settled` as stock; Codex: Emacs header shows the stored model, web the catalog default |
-| Codex import, Codex repository prompt links | external | Codex CLI and model |
-| HTML clipboard paste in a browser | external | GUI frame and browser paste |
```

In HANDOFF.md, under "Remaining work" item 1, drop "Codex import" and "browser HTML paste".

## Not verified

- Web paste checks need `T3_SCREENS_DIR`; batch runs check the Emacs side only.
- No real Codex CLI (turns, `thread/read`) or GUI clipboard; converter bytes go to a synthetic paste.
- (Closed in the Follow-up below: pasted mentions now render as chips.)

## Follow-up

Three differences against stock closed.

1. **Imported Codex model.** Stock's composer (`resolveAppModelSelectionForInstance`) keeps a stored slug only if the instance's catalog has it (by slug, name, or alias), or if the driver is a runtime-catalog one (opencode, antigravity, cursor, pi, acpRegistry). Otherwise it shows the instance's `isDefault` model, or the first one, and a send uses that. `t3-shell-effective-model-selection` applies this rule to the header. Before the first send, `t3-shell--dispatch-input` sends `set-model-selection` when the shown model differs from the stored one. shell-import-codex asserts the header shows "Fake Codex Main" and that a send stores `fake-codex-main`. The stored model was `gpt-6-astra`.
2. **Linked pull request.** `t3-shell-current-pull-request` follows `resolveThreadCurrentPullRequestLink`. It skips stack-dismissed links. A single open link wins; with several open links, the newest `linkedAt` wins; with no open link, the newest `snapshot.updatedAt` wins. It falls back to `branchPullRequest`. The header shows a clickable segment, "#7: Fixture pull request · Open". Click, RET, or `t3-shell-open-pull-request` opens the URL. shell-github asserts the segment text and the URL.
3. **Pasted mentions.** Stock drops mention records on paste and shows an "Unavailable context" chip. The reference text it sends is unchanged. A yank in T3 Shell now covers each reference with a display chip. A reference without a record shows "◌ LABEL", with help-echo "Unavailable context, LABEL". A reference with a record shows "@TITLE". The sent text stays unchanged. shell-prompt-links step 05 asserts the chip and the sent text (no records).

Runs (`T3_BIN=$S/t3srv/node_modules/.bin/t3 tests/stock/run.sh NAME PORT`), all PASS: shell-import-codex 39767, shell-github 39768, shell-prompt-links 39781 (all three with `T3_SCREENS_DIR`), shell-two-threads 39782, shell-compose 39783, shell-links 39784. shell-links also starts its own second server on 38720, which is outside my range. ERT: t3-shell-unit 39/39, t3-shell-links-unit 32/32. Byte-compile is clean.

Shots: `shell-import-codex/01-imported`, where both clients show "Fake Codex Main Medium". `shell-github/01–04`; in 03 the Emacs header shows "#7: Fixture pull request · Open" and stock's panel shows "#7: Fixture pull request". `shell-prompt-links/01–05`; 05 shows "◌ mention fixture.txt" beside stock's dashed-circle chip.

Helper diff (optional; it would make rule 1 exact). Without it, T3 Shell treats the instance's first model as its default and applies no runtime-catalog exception.

```diff
--- a/helper.ts
+++ b/helper.ts
@@ launchOptions models
     capabilities: model.capabilities,
+    isDefault: model.isDefault === true,
+    driver: provider.driver,
     supportedRuntimeModes: provider.supportedRuntimeModes,
```

Not handled:
- PR stack chains are not modelled; the newest link wins instead.
- Model slug normalization is not applied.
- `set-model-selection` is a separate call, not `modelSelection` on dispatch, because the helper's `send` has no such field.
