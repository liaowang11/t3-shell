# T3 Shell: ACP registry sessions

The "ACP registry sessions" row can move from external to done.

## What changed

- **Index key:** **`i`** imports an ACP session for the checkout at point; **`C-u i`** deletes one.
- **helper.ts:** adds `acp-instances` (the `acpRegistry` providers from the server config, with `nativeSessions`) and three proxies: `acp-sessions` (pages with `cursor`), `acp-session-import` and `acp-session-delete`. `dist/` is rebuilt in this worktree; git ignores it.
- **t3-shell-acp.el** (new; a separate file, because t3-shell-projects.el is 876 lines): `t3-shell-acp-sessions`. It works as stock does:
  - Pick an agent only when more than one is ready.
  - Pick a session from a list that shows title and id, annotated with update time, directory, and Import / Imported / History pending.
  - Import it and open the thread. A session already imported opens directly; one with pending history imports again.
  - With `C-u`: delete. Only when the agent advertises `canDelete`, only sessions never imported, after a confirmation.
- **t3-shell-projects.el:** an autoload, the `i` binding and one commentary line.
- **tests/stock/stub-acp.mjs:** an ACP v1 agent on stdio. Its state lives in a file because T3 starts a new agent process for every call. It logs every request.
- **tests/stock/fake-provider.sh:** opt-in `FAKE_PROVIDER_ACP_STATE` adds an `acpStub` instance. When the variable is unset, the generated settings.json is byte-identical to HEAD's (checked with `cmp`).

**Your call:** the ACP helper methods pass the server's `AcpRegistryOperationError` message through to Emacs, for example "Provider instance noSuchAcp was not found." The other helper methods return fixed strings. The scenario asserts this pass-through.

## Checks (all PASS)

- `T3_BIN=$S/t3srv/node_modules/.bin/t3 tests/stock/run.sh shell-acp 39890` passes (batch and with `T3_SCREENS_DIR`). It asserts the server's error text, both sessions listed with Import, one new thread showing the replayed user and agent text, re-list marked Imported with no second `session/load`, and `C-u i` offering and deleting only the never-imported session.
- shell-import, shell-projects, shell-projects-manage, shell-two-threads pass; ERT acp (4, failed first), projects (12), core (36) pass; byte-compile clean.

## Screenshots (docs/screenshots/parity/shell-acp/)

The web side is `/settings/providers?instanceId=acpStub` after clicking "List sessions".

| Pair | Both clients show |
| --- | --- |
| 00-sessions | Alpha and Beta, both importable |
| 01-imported | The same thread with the replayed question and answer |
| 02-relisted | Alpha Imported, Beta importable |
| 03-deleted | Only Alpha, Imported |

Emacs also shows the directory; its shots render `*Completions*` with `display-completion-list` under a stubbed `completing-read`. The hostname and home paths in the settings shots are masked.

## Shared-file diffs to apply

Checked with `git apply --check --unidiff-zero`; saved at scratchpad/acp-ledger.diff.

```diff
--- a/docs/T3-SHELL-PARITY.md
+++ b/docs/T3-SHELL-PARITY.md
@@ -103,0 +104 @@
+| ACP registry sessions: list, import, reopen, delete (`i` / `C-u i` in the project index) | shell-acp, t3-shell-acp-unit | 00–03 | done | pair checked against stock's provider settings "Native sessions": same sessions, Import/Imported state, deletion; fixture tests/stock/stub-acp.mjs (local ACP agent); Emacs also shows the session directory |
@@ -125 +125,0 @@
-| ACP registry sessions | external | ACP agent with session listing |
--- a/HANDOFF.md
+++ b/HANDOFF.md
@@ -26 +26 @@
-1. External ledger rows: T3 Connect, hosted clone, GitHub PR prompt links, Codex import, ACP registry sessions, delegated attention, nested subagent attention, browser HTML paste. Keep them open until a disposable account or fixture exists.
+1. External ledger rows: T3 Connect, hosted clone, GitHub PR prompt links, Codex import, delegated attention, nested subagent attention, browser HTML paste. Keep them open until a disposable account or fixture exists.
```

## Diff

```
 helper.ts                    | 32 ++++++++++++++++++++++++++++++++
 t3-shell-projects.el         |  6 +++++-
 tests/stock/fake-provider.sh | 10 +++++++++-
 3 files changed, 46 insertions(+), 2 deletions(-)
```

Untracked: t3-shell-acp.el, tests/t3-shell-acp-unit.el, tests/stock/{stub-acp.mjs,shell-acp.el,shell-acp.setup.sh}, docs/screenshots/parity/shell-acp/ (8 PNGs), this report.

## Not verified

Paging (`nextCursor`), pending-history repair, resume-only agents, a real ACP agent, the command outside the index, the multi-agent prompt, a live minibuffer, `run-all.sh`.
