# T3 Shell projects, phase 2 (agent report)

Scope: `t3-shell-projects.el`, `tests/t3-shell-projects-unit.el`, `tests/stock/shell-projects.*`,
`tests/stock/shell-import.*`, new `tests/stock/shell-projects-settings.*` and
`tests/stock/shell-projects-manage.*`. Ports used: 38200–38243 (second servers at port + 50).
Nothing committed; no shared file edited.

## What changed in `t3-shell-projects.el`

| Change | Why (old scenario / pair) |
| --- | --- |
| Group change (`r`, `P`, `A`, `D`) asks **every** server's `project-group-preflight` first and writes nothing if one refuses (`t3-shell-projects--each`, new `--all`); message `T3: second: … does not permit project changes. (no checkout changed)`; optional callback `(CHANGED FAILURE)` | Bug: the old per-checkout preflight let the writable server change while the read-only one refused (ERT failed with `project-update` sent to "one"). project-group-updates read-only |
| Shared settings editor `S` (`t3-shell-projects-settings`, `-settings-for`, `-settings-save`, `t3-shell-projects-settings-mode`, `C-c C-c`/`C-c C-k`): JSON of the overrides all checkouts share (per-server `project-settings`, intersected), header `N linked checkouts · C-c C-c saves changes to common overrides`; save re-reads the group's members (refuses if they changed), runs `project-settings-preflight` on every server, then `project-settings-save` server by server | project-group-updates (settings), group-preferences (header), projects-history-main PROJECT_SETTINGS |
| Filter (`/`) matches the row name **or any member checkout's name** | project-index-activity |
| `C-u RET` lists several chosen groups' threads together (`completing-read-multiple`) | group-preferences (multi-group scope) |
| `w` copies the checkout's path (asks which checkout on a multi-checkout group) | projects-history-main COPY_CHECKOUT (index row part) |
| `+` create a managed project (`project-create`), `B` browse server folders and add (`project-browse`), `C` clone by URL (`clone-start`), `H` hosted clone (`clone-hosts`/`clone-lookup`, unrun), `L` clone list `*T3 Clones*` fed by `project-clones` frames on `t3-shell-client-event-functions` (`c` cancel, `r` retry, `g` re-watch); a finished clone prints `T3: Cloned NAME (PATH)` and refreshes the index | projects-history-main MANAGED_PROJECT, folder browsing, CLONE; the web pair shows stock's "Cloned server-clone" toast |
| A group editor and its save use the same members: a hidden archived checkout neither joins the editor nor makes every save fail with "checkouts changed" | Found in review; ERT `t3-shell-projects-settings-ignore-hidden-archived-checkout` failed first |
| Group names follow stock's `deriveProjectGroupLabel` (shared custom title, else repository display name such as `octocat/Spoon-Knife`); scratch is `No project` | Found by the 01-index pair: Emacs said `group-second` (whichever server listed first) where stock said `octocat/Spoon-Knife`. Also closes the STATUS open item about cross-server group titles |

## Ledger rows (docs/T3-SHELL-PARITY.md, Projects)

All evidence below passed in batch and again in screens mode (`T3_SCREENS_DIR`); shots are in
`docs/screenshots/parity/<scenario>/`.

### Closed

**Index, groups across servers, …, default project**: `shell-projects`, shots 01–05. New assertions:
the filter `^sub ` keeps the group row (3 threads, Unread) by its member checkout and hides the
unrelated project; `S` on the group under repository_path grouping shows `2 linked checkouts`.
Checked:
- 01-index: both say `octocat/Spoon-Knife` and `unrelated`. Emacs counts 2 threads and
  "3 checkouts, second, stock". The web client is paired with the main server only, so it shows
  that server's thread. This is by design.
- 02-group-threads: the Emacs scoped list, `*T3 Group: octocat/Spoon-Knife*`, shows Group member
  two @ second · main, Group member one @ stock · main, and Old group member paged into Settled.
  Stock's sidebar at `/` is unfiltered and shows member one under octocat/Spoon-Knife plus the
  unrelated thread. Its project filter is a context-menu action the web shooter cannot click.
  Stock's `/projects/$projectKey` route only redirects to Settings → Projects (read in
  `routes/projects.$projectKey.tsx`), so it has no project thread view to pair with. In the final
  run, the paged-in settled row has lost its detail line (`group-first @ stock`). That comes from
  the sidebar's uncommitted rework, not from this module.
- 03-working: Emacs shows `octocat/Spoon-Knife` with 3 threads and Working; the web sidebar
  shows Working 1.
- 04-renamed: both say `Spoon group` and `unrelated`, and the group is restored.
- 05-settings: Emacs shows `*T3 Settings: octocat/Spoon-Knife*`, the JSON `{}` with
  "2 linked checkouts". Web shows Settings → Projects for `octocat/Spoon-Knife` across All
  environments and All checkouts (name, icon, pin, archive, model, workspace). The editor is
  JSON by design, and the web form edits the same overrides.

**Import native sessions**: `shell-import`, shot 01-imported. Checked: same prompt and reply,
header Opus 5.5 Medium / Full access / import-root as stock. **Difference, open (shared file)**:
stock marks the imported thread "Settled just now · Un-settle" and lists it under Settled 1. The
T3 Shell header shows `○ new`: `t3-shell--status-icon` in `t3-shell.el` falls through to "new"
for a settled thread with no run, and the shell has no settled line. Codex import is still
external.

**Shared settings editor, settings header**: `shell-projects-settings`, shots 01–03, plus the
read-only variant, shots 01–02. Assertions:
- per-checkout editors save their own overrides;
- the group editor shows exactly `{"defaultAutoPull": true}` under "2 linked checkouts", with no
  checkout prompt;
- a shared save sets `enableAgentDeviceAccess:false` on both servers, drops the common
  `defaultAutoPull`, keeps each checkout's own `defaultRuntimeMode`, and leaves the unrelated
  project's override;
- after another editor changes the second checkout, the open group editor's save fails with
  "settings changed" and the first server keeps its value.

Removal steps:
- declining `D` on a checkout row keeps the checkout and its thread (`user-error "Not removed"`);
- `D` on one checkout in the checkouts view removes only that one, and the group becomes
  "2 checkouts";
- `D` on the group removes the rest on both servers and their threads, while `kept.txt` stays in
  every root and the unrelated project is unchanged.

Read-only variant (`T3_TEST_GROUP_UPDATES_VARIANT=read-only`): the second server reconnects with
an `orchestration:read` token.
- Pinning the group returns `(0 "second: … does not permit project changes. (no checkout changed)")`,
  and the command shows the same message. Neither server has `pinnedAt`.
- A group settings save fails with "does not permit saving", and the first server keeps
  `enableAgentDeviceAccess:false`.

Checked:
- 01: the Emacs editor shows `defaultAutoPull: true`. The web Source control page for the project
  shows "Automatically pull" on with the override marker. Web names the project `update-first`
  because it sees one member on its server.
- 02-one-removed: the Extra checkout thread remains on both clients, and the first checkout's
  thread is gone.
- 03-group-removed: Emacs lists only "Unrelated checkout" (0 threads). The web client has no
  threads and asks "Choose a project to start".
- read-only 01: the same pair as the default variant (`defaultAutoPull: true` under
  "2 linked checkouts"; web "Automatically pull" on for update-first).
- read-only 02: Emacs only. The index is unchanged and the echo area shows
  `T3: second: The T3 session does not permit project changes. (no checkout changed)`.

**Scope of several groups, clone, create/browse**: `shell-projects-manage`, shots 01–03.
Assertions:
- `+` lists the managed project (with a directory) in the open index;
- `B` from `extra/` enters `extra-project/`, then "Add this folder" adds it with the given title;
- `C` with a `file://` bare repo reaches `done` in `*T3 Clones*`, prints `T3: Cloned server-clone`,
  lists the project, and its launch options carry branch `main` and a `.git` directory;
- `w` copies the clone's path;
- `C-u RET` on Cloned + Browsed lists both their threads and not the home project's thread.

Checked:
- 01-created: web Settings → Projects shows the same managed project name.
- 02-clones: Emacs lists the clone done, checkout, 100%, stock, with the echo
  `T3: Cloned server-clone (PATH)`. Web shows the toast "Cloned server-clone PATH" with Open
  project. The first screens run found the missing message and a cramped clone list (Progress and
  Server cut off); both were fixed and the pair was re-shot.
- 03-several-groups: Emacs shows `*T3 Group: Cloned project + Browsed project*` with Browsed
  thread and Clone thread (main). The unfiltered web sidebar also shows Home thread, which the
  Emacs scope leaves out on purpose.

### Still open

- Hosted clone: ported (`H`) but external (needs a source-control host account).
- `/projects/<key>` in stock only redirects to Settings → Projects, so no web project thread
  view exists to pair with the scoped list.
- Group removal does not re-check membership before deleting. The settings save does, and the
  old UI did both. Low risk; not ported.
- Copying a thread's worktree path or branch from a thread row: sidebar, not mine.
- Imported thread status in the shell header (`○ new` where stock shows Settled): shared UI.

## Test-first accounting

- Failing test first, then code:
  - whole-group preflight, settings editor (common overrides, header, preflight before save),
    member-name filter, copy path, `C-u RET` scope and the clone list (6 ERT failures before the
    code);
  - stock's group label;
  - the clone done message;
  - the hidden archived checkout (ERT).
- Not test-first:
  - The `No project` scratch label was edited before its assertion was added. The assertion
    would have failed against the old `"scratch"`, but I did not run it first.
  - `+` create, `B` browse, `C` clone and `L` list have no ERT. Their stock scenario
    (`shell-projects-manage`) was written after the code and passed on its first complete run, so
    it never showed a failure.
  - `H` hosted clone has no test at all.
  - Removal decline and removal of one checkout needed no code change: `--members` already
    handled checkout rows. The scenario only adds evidence.

## Patches needed in shared files

1. `tests/stock/run-all.sh`: run the new read-only variant (keep the old line until M8 deletes
   project-group-updates):
   ```diff
    run project-group-updates T3_TEST_GROUP_UPDATES_VARIANT=read-only
   +run shell-projects-settings T3_TEST_GROUP_UPDATES_VARIANT=read-only
   ```
2. `docs/T3-SHELL-PARITY.md`, Projects table:
   ```diff
   -| Index, groups across servers, checkouts, activity, scoped list, paging, search, new, order, default project | shell-projects | 01–04 | partial | pairs not taken |
   -| Import native sessions | shell-import | 01 | partial | pair not taken; Codex import external (no Codex CLI) |
   -| Shared settings editor, settings header | — | — | gap | group-preferences, project-group-updates |
   -| Scope of several groups, clone, create/browse | — | — | gap | hosted clone external (account) |
   +| Index, groups across servers, checkouts, activity, scoped list, paging, search, new, order, default project, member-name filter | shell-projects | 01–05 | done | checked: group names match stock (`octocat/Spoon-Knife`, `Spoon group`); the web client sees only the main server, and its project filter is a menu, so 02 pairs the scoped list with the unfiltered sidebar |
   +| Import native sessions | shell-import | 01 | partial | pair checked: same history and header; stock marks the imported thread Settled, the shell header says `new` (shared UI); Codex import external |
   +| Shared settings editor, settings header, whole-group preflight, removal | shell-projects-settings (+ read-only variant) | 01–03, ro 01–02 | done | JSON editor by design (web: settings form); read-only server refuses before any write |
   +| Scope of several groups, clone, create/browse, copy path | shell-projects-manage | 01–03 | done | hosted clone ported, external (account) |
   ```
3. `docs/T3-SHELL-STATUS.md`:
   ```diff
   -| group-preferences | partial: `shell-projects` saves repository_path as the default and one checkout as separate, read back by a fresh Emacs, and reverts with inherit; a scope of two distinct groups and the settings header ("2 linked checkouts") have no T3 Shell equivalent yet | projects phase 2 |
   -| project-index-activity | partial: `shell-projects` shows Working → Unread → cleared on the group row, with only the checkout that ran marked in the checkouts view and the unrelated project blank; filtering the group by a member checkout's name is untested | M6 |
   +| group-preferences | covered: `shell-projects` (grouping preferences saved and read back, settings header "2 linked checkouts" under repository_path), `shell-projects-manage` (C-u RET scope of two groups) | — |
   +| project-index-activity | covered: `shell-projects` (Working → Unread → cleared, checkout isolation, the filter matching a member checkout's name keeps the group's count and activity) | — |
   -| project-group-updates | partial: `shell-projects` renames, pins, archives and restores a group on both servers without asking for a checkout, and removes a project; untested: the shared settings editor (common overrides, stale-editor rejection), a read-only server failing the preflight for the whole group, declining removal, removing one checkout from the checkouts view | projects phase 2 |
   +| project-group-updates | covered: `shell-projects` (rename, pin, archive on both servers), `shell-projects-settings` (shared settings editor, stale-editor rejection, declining removal, one checkout from the checkouts view, the rest of the group) and its read-only variant (whole-group preflight for pin and settings) | — |
   -| projects-history-main, e2e-workflows | gap | M6/M7 |
   +| projects-history-main, e2e-workflows | partial: MANAGED_PROJECT, folder browsing, CLONE (by URL) and PROJECT_SETTINGS are covered by `shell-projects-manage` and `shell-projects-settings`; the thread-row COPY_CHECKOUT (worktree path and branch) belongs to the sidebar; the other branches belong to M2–M5 modules | M6/M7 |
   -- [ ] Projects phase 2: shared settings editor (project-group-updates, settings header), a scope of several groups, clone, create/browse a directory.
   -- [ ] `shell-import.setup.sh` sources `import-claude.setup.sh`; inline it before M8 deletes the old scenarios.
   -- [ ] A cross-server group's title comes from whichever server `t3-shell-environments` lists first until its checkouts share a title.
   +- [x] Projects phase 2: shared settings editor (`S`), whole-group preflight, removal steps, several groups (`C-u RET`), clone (`C`, `L`, hosted `H` unrun), create (`+`), browse (`B`), copy path (`w`), member-name filter; `shell-projects-settings` (+ read-only variant), `shell-projects-manage`; report `docs/reports/t3-shell-projects.md`.
   +- [x] `shell-import.setup.sh` is self-contained.
   +- [x] A cross-server group's name follows stock's `deriveProjectGroupLabel` (shared custom title, else the repository display name).
   +- [ ] Imported (settled, never-run) threads show `○ new` in the shell header where stock shows Settled (`t3-shell--status-icon`).
   ```
4. `t3-shell-session.el`, so shell headers and buffer names agree with the index and stock:
   ```diff
   -          ((t3-shell-truthy (alist-get 'scratch project)) "scratch")
   +          ((t3-shell-truthy (alist-get 'scratch project)) "No project")
   ```
   Check first that no scenario matches the string `scratch` in a shell buffer name or header.

## Note for the sidebar owner

During this run, `t3-shell-sidebar-search` (uncommitted work in `t3-shell-sidebar.el`) changed
its choice shape from `(LABEL ENV . ID)` to `(LABEL ENV ID MESSAGE)`. That broke the old stub in
`shell-projects` ("Wrong type argument: t3-shell-env, nil"). The stub now accepts both shapes.

## Commands run

Unit tests and byte-compile:
- `emacs -Q --batch -L . -l tests/t3-shell-projects-unit.el -f ert-run-tests-batch-and-exit`
  - before the implementation: 6 of 10 new or changed tests FAILED, as expected;
  - the label test and the archived-member test each failed before their fix;
  - final: 12/12 PASS.
- byte-compile of `t3-shell-projects.el` (brief's command): clean.

Batch runs (`T3_BIN=$SCRATCH/t3srv/node_modules/.bin/t3 tests/stock/run.sh NAME PORT`), final:
- `shell-projects` 38206: PASS
- `shell-projects-settings` 38213: PASS
- `shell-projects-settings` read-only variant 38223: PASS
- `shell-projects-manage` 38233: PASS
- `shell-import` 38243: PASS
- after the archived-member fix: `shell-projects-settings` 38214 PASS, read-only variant 38224
  PASS, `shell-projects` 38207 PASS

Earlier batch failures, fixed:
- `shell-projects-settings` read `threads` as an object; it is a list.
- `shell-projects` broke on the sidebar choice shape (see the note above).

Screens runs (`T3_SCENARIO_TIMEOUT=600 T3_SCREENS_DIR=… run.sh …`):
- `shell-projects` 38205: PASS
- `shell-projects-settings` 38212: PASS
- read-only variant 38221: PASS
- `shell-projects-manage` 38232: PASS
- `shell-import` 38242: PASS

Earlier screens failures, fixed:
- the removed threads were checked without waiting, a race;
- the sidebar choice shape (see the note above).
