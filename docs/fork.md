# Fork Notes

This repository is a fork of [supabitapp/supacode](https://github.com/supabitapp/supacode).
The fork's working branch is `idachev-supacode` on the `idachev` remote; `main` only mirrors
upstream `origin/main`. This file lists where the fork deliberately differs from upstream, so
each upstream merge can keep those differences.

## License Enforcement Is Off By Default

Upstream 0.11.0 added licensing: a release build asks for a license after five local worktree
creations, checks Team entitlement leases, and blocks updates past a license's included
updates. The fork keeps all of that code, so upstream merges apply cleanly, but switches the
enforcement off with one build setting.

| Setting | Where | Default | Effect |
| --- | --- | --- | --- |
| `SUPACODE_LICENSE_ENFORCED` | `Configurations/Project.xcconfig` | `NO` | `YES` adds the `SUPACODE_LICENSE_ENFORCED` Swift compilation condition |

`LicenseBuild.isEnforced` (`supacode/Features/License/Models/LicenseSnapshot.swift`) is `true`
only for a Release build compiled with that condition:

```swift
#if DEBUG || !SUPACODE_LICENSE_ENFORCED
  false
#else
  true
#endif
```

- Debug builds (`make build-app`, `make install-dev-build`) never enforce, the same as upstream.
- Release builds (`make archive`) enforce only when the setting is `YES`.
- Settings → License stays visible either way; with enforcement off it limits nothing.

To build a Release with upstream licensing, set the value to `YES` in
`Configurations/Project.xcconfig`, or pass it in an `XCODE_XCCONFIG_FILE` override (the way
`.github/workflows/main.yml` passes `SUPACODE_RELEASE_DAY`), or on the command line:

```bash
xcodebuild -workspace supacode.xcworkspace -scheme supacode -configuration Release SUPACODE_LICENSE_ENFORCED=YES build
```

Check which condition a configuration gets:

```bash
xcodebuild -workspace supacode.xcworkspace -scheme supacode -configuration Release -showBuildSettings | grep SWIFT_ACTIVE_COMPILATION_CONDITIONS
```

### Keeping It On Upstream Merges

- A conflict in `Configurations/Project.xcconfig` usually comes from a version bump: keep
  upstream's `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`, and keep the fork's
  `SUPACODE_LICENSE_*` block at the end of the file.
- If upstream changes `LicenseBuild.isEnforced`, keep the `!SUPACODE_LICENSE_ENFORCED` term in
  its condition.
- If upstream adds a new licensing gate, make sure it reads `LicenseBuild.isEnforced` or
  `LicenseClient.isEnforced`, so the setting still switches it off.

## Sparkle Updates Are Off

The appcast at `SUFeedURL` serves upstream builds. Installing one would replace the fork, so
the fork never checks for updates. Update by pulling the fork and running
`make install-dev-build`.

- `SparkleUpdateDelegate.updater(_:mayPerform:)` (`supacode/Clients/Updates/UpdaterClient.swift`)
  throws for every check: scheduled, background and the manual **Check for Updates**, which
  shows the error "Updates are off in this fork build."
- `supacode/Info.plist` sets `SUEnableAutomaticChecks` and `SUAutomaticallyUpdate` to `false`,
  so Sparkle's own defaults do not schedule checks either.
- Settings → Updates stays visible; its switches no longer reach the network.

On upstream merges keep both. If upstream adds another way to start a check, make sure it
still goes through `mayPerform`.

## Sidebar: Active Above Pinned

Upstream shows the global **Pinned** section first and keeps a pinned row in **Pinned** even
while an agent or script runs in it. The fork shows **Active** first, and **Active** claims its
rows before **Pinned**:

- A command that holds a local terminal (anything that has not returned to the shell prompt, a dev
  server included) also puts the worktree in **Active**. `TerminalSessionMonitor` reads this from the
  process table every 2 s, for sessions not opened since launch too; the same command must be there in
  two polls, so a short one moves nothing. In ssh worktrees only agents and scripts count.
- Supacode ends terminal sessions only after an explicit action: archive, delete or Remove Repository. A
  worktree that merely disappears from the list (a `git worktree remove` elsewhere, an edited ssh address)
  keeps them, because an agent may work there; upstream's `prune` ends them. The orphan reaper at
  launch spares a session in which a command runs. Keep this on a merge.
- A pinned worktree that starts an agent, a script or a command moves into **Active**. It goes back to
  **Pinned** when it no longer classifies as active (`SidebarActiveClassification`).
- With **Group Active Rows** off, the row stays in **Pinned**.
- Hotkey slots and the menu bar list follow the same order: Active, then Pinned.
- Rows inside **Active** keep upstream's alphabetical order (unread first when "move notified
  worktree to top" is on). A newest-activity order was tried and reverted (`02e78b0c`):
  rows jumped on every agent or notification event.

The change lives in `computeHighlightHoists` and `computeSidebarStructure`
(`supacode/Features/Repositories/BusinessLogic/SidebarStructure.swift`) and in
`MenuBarSections.entries` (`supacode/Features/App/Models/MenuBarNotificationList.swift`).

### Keeping It On Upstream Merges

- If upstream edits `computeHighlightHoists`, keep Active computed first with no exclusions,
  and Pinned computed with `excluding:` the Active rows.
- Keep `.active` before `.pinned` in the sections list, in `computeHotkeyOrdering`, and in
  `MenuBarSections.entries`.
- The tests `pinnedActiveRowMovesIntoActiveAboveThePinnedSection` and
  `entriesRenderInActiveThenPinnedThenUnreadOrder` fail if a merge brings back the upstream order.

## Sidebar Filter Field

A filter field sits above the sidebar list (⇧⌘F focuses it, **View > Filter Sidebar**; Esc
clears it and focuses the selected worktree's terminal, as in the web app). It finds rows with
the same rules as the Android and web apps of Supacode Remote:

- One trimmed, lowercased needle; no tokens, no diacritic folding.
- A substring match, or a fuzzy one: 0 edits for up to 3 characters, 1 for 4-5, 2 for 6 and
  more (missing, extra, changed letter or two swapped neighbours).
- Searched: the repository's displayed name, and a row's title (custom, else displayed name),
  worktree name and branch. Not searched: tab titles, paths, group names.
- A repository name match keeps all its rows. Otherwise only matching rows stay; an empty
  repository, group or Active / Pinned section disappears. Groups, repositories and branch
  folders show expanded while filtering, without changing their stored collapsed state.
- ⌃1..⌃9 and next / previous worktree walk the visible (filtered) rows, collapsed or not.
  Repository and worktree reordering is off while filtering, and the group / branch-folder
  chevrons do not change the stored collapse state.

`SidebarFilter` (`supacode/Features/Repositories/BusinessLogic/SidebarFilter.swift`) holds the
matcher. `recomputeSidebarStructureIfChanged` builds `filteredSidebarStructure` next to the
unfiltered `sidebarStructure`, which stays the source for the remote snapshot and drag order.

### Keeping It On Upstream Merges

- Keep the `filter:` parameter of `computeSidebarStructure`, applied after
  `computeHighlightHoists` (the menu bar reuses that function unfiltered).
- `SidebarFilterTests` locks the matching rules.

## Terminal Layout: Splits in Each Tab

Upstream #786 (`58438348`) replaced the old "split per tab" terminal layout with "tabs per
split": one split tree per worktree, and every pane has its own tab strip. The fork adds a
global setting that brings the old behaviour back on top of the new model. Upstream's layout
stays the default, so a merge that does not touch the layout code needs no attention.

| Setting | Where | Default | Values |
| --- | --- | --- | --- |
| Terminal Layout | Settings → Terminal; `terminalLayoutMode` in `~/.config/supacode/config.json` | `tabsPerSplit` | `tabsPerSplit` ("Tabs in Each Split", upstream), `splitPerTab` ("Splits in Each Tab") |

In **Splits in Each Tab** a worktree has one tab strip above its panes. Each top-level tab
holds its own split tree and zoom, and each split holds exactly one terminal. ⌘T opens a
top-level tab, ⌘1…9 and next / previous switch top-level tabs, and ⌘W closes the focused
terminal; closing the last terminal of a tab closes the tab. There is no separate "close the
whole tab" command (owner's decision).

Switching the setting converts every open layout at once, and no terminal closes. Tabs per
split → splits in each tab: the current split, with each pane's selected tab, becomes tab 1,
and every other tab becomes its own tab. Back: the selected tab's split becomes the panes, and
the terminals of the other tabs go as tabs into the focused pane, so their split arrangement is
lost. A hand edit of `terminalLayoutMode` in `config.json` applies at the next launch.

The design is in [plans/done/2026-10-23-split-per-tab-mode-design.md](plans/done/2026-10-23-split-per-tab-mode-design.md).
The main pieces:

- Model: `PaneLayout` keeps a flat `panes` list for every group, plus one split tree per group
  (`PaneGroup`, `parkedGroups`, `activeGroupID`), in
  `supacode/Features/Terminal/Models/PaneLayout.swift`. In upstream mode the group fields are
  empty.
- Reducer: `LayoutFeature.State.mode` and the group actions in
  `supacode/Features/Terminal/Reducer/LayoutFeature.swift`; `TerminalsFeature.layoutModeChanged`
  converts every layout.
- Persistence: the schema stays at version 2. The stored `layout` is always an upstream-shaped
  layout that holds every terminal, and the grouping is an optional `splitPerTab` sidecar on
  `LayoutRecord`. An upstream build reads the layout flattened and kills no session.
- Views: `WorktreeGroupStripView.swift` is the top-level tab strip.

### Keeping It On Upstream Merges

- Keep `tabsPerSplit` as the default and keep upstream's code paths for it unchanged.
- A new `LayoutFeature.Action` needs a row in `LayoutFeature.isExemptFromConsistencyCheck`,
  `TerminalsFeature.canAffectVisibility`, `RecentTerminals.canChangeCurrentTab` and, if it
  removes tabs, `RecentTerminals.canRemoveTabs` (it has a `default`, so the compiler does not
  catch a miss).
- Code that lists every terminal (the launch reaper, `allContentIDs`, Recent Terminals pruning,
  the sidebar projection) must read the flat `panes`. Code that picks a pane for focus must pick
  from the active tree, never from `panes.first`.
- If upstream bumps the layouts schema, keep the `splitPerTab` sidecar optional and keep the
  stored `layout` in the upstream shape.
- The suites `SplitPerTabLayoutTests`, `LayoutFeatureSplitPerTabTests`,
  `LayoutsSplitPerTabPersistenceTests` and `WorktreeGroupStripTests` fail if a merge breaks the
  mode.

## Agent Session Resume After Reboot

zmx sessions do not survive a reboot, so after a restart Supacode restores each pane with its
cwd and frozen grid, and `zmx attach` starts a fresh shell. The fork types and runs the coding
agent's resume command in such a pane, so the conversation comes back. Upstream does nothing here.

| Setting | Where | Default | Effect |
| --- | --- | --- | --- |
| Resume agents after restart | Settings → Developer; `resumeAgentSessionsAfterRestart` in `~/.config/supacode/config.json` | on | off: nothing is typed after a restart, no resume sheet, no sidebar marker |

The command is typed and run with Enter. Its first word is bare, so your shell aliases apply,
and the session id is shell-quoted:

| Agent | Typed command |
| --- | --- |
| claude | `claude --resume '<id>'` |
| codex | `codex resume '<id>'` |
| grok | `grok --resume '<id>'` |
| agy (best effort) | `agy --conversation '<id>'` |

A pane gets its command only when all of these hold:

- The setting is on.
- The pane's zmx session is gone at launch. Supacode probes the live zmx sessions once per
  launch, before any restored pane can attach. If the probe fails, nothing is typed and a
  `resume skipped: liveness probe failed` warning is logged.
- The worktree is local (never SSH) and zmx is available.
- The agent did not exit explicitly while the app ran (the clear rule below).
- The SessionStart hook captured a record for the pane. The hook adds `session=<uuid>` to the
  OSC 3008 presence metadata, read once from the hook's stdin, and the id is stored per pane as
  `TerminalContentState.agentSession` (JSON key `agentSession` in the `layoutsFile` JSON blob in
  UserDefaults).

**Pending.** A pane is pending when all of these hold (one rule for the sheet, the palette entry,
the menu item and the sidebar marker):

- The pane has a stored record (`TerminalContentState.agentSession` is not nil).
- The setting is on.
- The worktree is local (no SSH host) and is known to the app.
- The launch liveness probe is done, and the pane's `supa-*` zmx session is not in its live set.
  If the probe failed, or zmx cannot spawn a session, nothing is pending.
- The pane did not spend its resume slot in this process (no first spawn yet).

**The resume sheet.** After launch, when the probe is done, the repositories are loaded and
something is pending, the "Resume agent sessions" sheet opens:

- One row per pending pane: `repository / worktree`, the stored tab title, the agent and the
  first 8 characters of the session id (the tooltip shows the full id). Every row is ticked.
- "Resume selected" (Return) wakes the ticked panes in the background, one per second, in row
  order. A woken pane is not shown and the selection and focus do not change. The pane types
  and runs its resume command as above. To see the result, open the worktree.
- "Not now" (Esc) closes the sheet. An unticked or dismissed pane stays lazy: it runs its resume
  when it is first shown, and its worktree keeps the sidebar marker.
- The sheet decides once per launch. It does not open again by itself, also when the setting is
  turned on later. It follows pending live: a pane that you open meanwhile drops off, and the
  sheet closes itself when nothing is pending.
- Reopen it with ⌃⌘R, the menu item Worktrees → "Resume Agent Sessions…", or the command palette
  entry "Resume Agent Sessions". The menu item is disabled and the palette entry is absent while
  nothing is pending. The palette entry is visible on an empty palette query.
- Each wake spawns a surface, a `zmx attach` and an agent; the 1 s stagger keeps that load low.
  A woken pane is hidden, so it hibernates after the usual 5-minute grace. Hibernation only
  detaches; the agent keeps running in zmx. A memory-pressure detach in the first moments after
  a wake can lose the typed command (accepted risk); the next launch retries.

**The sidebar marker.** A worktree with at least one pending pane shows `arrow.clockwise.circle`
(secondary color) in the sidebar row, before the hibernation "zzz" marker; both can show. The
tooltip says an agent session waits for a resume and names ⌃⌘R. The marker goes away when the
last pending pane of the worktree is claimed (a background wake or a lazy show), when the setting
is turned off, and it is absent after a relaunch where the zmx sessions are still alive. Turning
the setting on again brings back the markers of the panes that are still unclaimed.

How it behaves:

- There is one record per pane, and the last valid local SessionStart wins (panel decision
  ОВ2). A start is stored only when it carries a session id and the pid of a hook that ran on
  this machine. The id must be a UUID of exactly 36 characters, and the typed command checks
  that again. Claude `/clear` gives a new id, and `--resume` keeps the same one.
- Every first spawn of a pane, whatever its origin, spends that pane's one resume slot for the
  process, and the claim runs before the checks for `.restored`, the setting and the record. So
  a pane that already ran in this process, such as a rebuild after an unexpected zmx close, never
  gets the command typed into its live session. A re-wake is not a first spawn and never claims.
- Typing the command does not clear the record. The resumed session is alive at the next
  launch, so nothing is typed again. The command is typed again at any later launch where the
  pane's zmx session is gone and the record is still there, such as another reboot or a zmx
  session killed while the app was closed.
- Codex and agy fire SessionStart at the first prompt, so a pane that never got a prompt has
  nothing to resume.

**Clear rule.** Resuming an ended session is harmless, while losing the resume after a reboot is
the failure. So the record is cleared only on an unambiguous explicit exit seen while the app
runs:

- A SessionEnd clears only the record of the same agent, and only when it carries no session id
  or the stored one. A late end of an old session or an end from another agent keeps the record.
- claude: SessionEnd `reason` is `prompt_input_exit`, `clear` or `logout`.
- codex: any SessionEnd (it sends none on HUP or TERM).
- grok and agy: never by SessionEnd. A grok pane closed with `/exit` is resumed, which is
  harmless.
- An agent pid death never clears the record: at logout or reboot a liveness sweep could see the
  agent dead before the app quits.

**Codex asks for one review after the update.** The update changes the codex hook commands
(SessionStart captures the id, and a new SessionEnd entry is added). Codex keeps a trust hash per
hook and shows its own "Hooks need review" prompt on the next codex start. Approve it once.
Supacode never writes the codex trust hashes, because that would bypass codex's review gate.
Until you approve, codex panes most likely get no record and no resume, and nothing errors (not
confirmed). Agents that are already running keep their old hooks until they restart, so those
panes get no resume either.

**Known risk.** OSC 3008 signals are unauthenticated. Anything that writes to the pane (for
example `cat` of an untrusted file, or remote output) can plant, replace or clear the pane's
resume record. The typed command has a fixed form with a strict, shell-quoted UUID, so no
arbitrary command can run. But after a reboot the pane may resume a wrong or non-existent
session, or lose its real resume. The owner accepted this risk on 2026-10-26 (a single-user
work machine), so no hardening is planned. Turn the setting off to opt out.

If your Ghostty config sets `command` (a program other than a shell), the restored pane runs that
program, and the typed resume would reach it as input. Turn "Resume agents after restart" off
in that case. Supacode cannot read Ghostty's `command` value, because the Ghostty C API exposes
no value for it.

**Logging.** Each resume decision writes one `SupaLogger` line. `<short>` is the first 8
characters of the session id.

| Category | Line | Level | When |
| --- | --- | --- | --- |
| `TerminalContentBuilder` | `resume typed: agent=<a> session=<short> content=<uuid>` | info | the command is typed |
| `TerminalContentBuilder` | `resume skipped: <reason> agent=<a> session=<short> content=<uuid>` | info | a pane with a record is skipped; reason `settingOff`, `remote` or `zmxMissing` |
| `TerminalContentBuilder` | `resume skipped: unsupported record agent=<a> content=<uuid>` | warning | the record gives no command |
| `TerminalContentBuilder` | `resume skipped: no record content=<uuid>` | debug | a first spawn without a record |
| `TerminalContentBuilder` | `resume skipped: not restored content=<uuid>` | debug | a first spawn that is not a restore |
| `Terminal` | `resume claim refused: live content=<uuid>` | debug | the pane's zmx session was alive at launch |
| `Terminal` | `resume claim refused: already claimed content=<uuid>` | debug | the slot is already spent |
| `Terminal` | `resume claim refused: no gate content=<uuid>` | debug | the liveness probe failed |
| `Terminal` | `resume skipped: liveness not captured` | warning | a spawn before the probe ended |
| `Terminal` | `resume skipped: liveness probe failed` | warning | the probe failed |
| `Terminal` | `background wake skipped: tab <uuid> gone` | debug | the woken tab no longer exists |
| `App` | `resume picker shown: <n> pending` | info | the sheet opens |
| `App` | `resume requested: <k> of <n> selected` | info | "Resume selected" |
| `App` | `resume wake sent: worktree=<id> tab=<uuid>` | info | one background wake |
| `App` | `resume wake skipped: no longer pending content=<uuid>` | debug | a queued pane was claimed or closed meanwhile |
| `App` | `resume picker closed: nothing pending` | debug | the sheet closes itself |
| `App` | `resume picker not shown: <n> pending, open=<bool>` | debug | a reopen request is refused: nothing is pending, or the sheet is already open |

A re-wake of a hibernated pane logs nothing. In a release build `SupaLogger` writes to the
unified log with the subsystem `app.supabit.supacode` and the category from the table (debug and
info go out as `notice`, so they show without extra flags). Watch them live:

```bash
log stream --style compact --predicate 'subsystem == "app.supabit.supacode" AND eventMessage CONTAINS "resume"'
```

Or filter Console.app on subsystem `app.supabit.supacode` and the text `resume`. A DEBUG build,
such as the one from `make install-dev-build`, only prints `[<category>] <message>` to stdout and
writes nothing to the unified log. To see those lines, quit the app and start its binary from a
terminal:

```bash
/Applications/supacode.app/Contents/MacOS/supacode 2>&1 | grep -i resume
```

**How to verify** (design Section 10 of the picker spec):

1. Run `make install-dev-build` and restart the app. In Settings → Developer, check that the
   Claude and Codex integrations are installed and up to date: only an `.outdated` integration
   is reinstalled automatically, and a missing one stays missing, so no record is captured.
   Check that "Resume agents after restart" is on.
2. Open three local worktrees, A, B and C. Start `claude` in a pane
   of A and of B, and `codex` in a pane of C. Send one prompt to each, and approve the codex hook
   review once. Note `echo $SUPACODE_SURFACE_ID $ZMX_DIR` in each pane. Select A last.
3. Quit Supacode. With that `ZMX_DIR`, run the bundled `zmx`
   (`<app>/Contents/Resources/zmx/zmx`) as `kill supa-<surface id>` for each pane, with the
   surface id in lower case (`SUPACODE_SURFACE_ID` is upper case, the session name is lower
   case; `zmx list` shows the exact names). This simulates the reboot: with the app down,
   nothing receives a SessionEnd.
4. Relaunch (from a terminal, as in **Logging**, to see the lines). Expected: the "Resume agent
   sessions" sheet lists the pending panes, every row ticked. A's row can show and drop at once,
   because A is selected and resumes lazily. B and C show the sidebar marker.
5. Untick C and press "Resume selected". Expected: without selecting B, B's marker goes away
   within a second. Open B: the pane ran `claude --resume '<id>'` and the conversation is back.
   Log: `resume picker shown`, `resume requested: 1 of 2 selected`, `resume wake sent`,
   `resume typed`.
6. Expected: C keeps its marker. Press ⌃⌘R: the sheet shows only C. Press Esc. Open C: it resumes
   lazily, and its marker goes away. ⌃⌘R now does nothing, and the palette has no "Resume Agent
   Sessions" entry.
7. Relaunch without killing anything: no sheet, no marker, nothing is typed.
8. Turn the setting off, repeat steps 3 and 4: no sheet, no marker, nothing is typed. Nothing is
   typed either when claude or codex was closed with `/exit`, or in a remote worktree.
9. Do one real reboot with agents in panes of several worktrees, and check the sheet and the
   resume after it.

A real reboot has not been tested yet, only killed zmx sessions. The designs are in
[plans/done/2026-10-26-agent-session-resume-design.md](plans/done/2026-10-26-agent-session-resume-design.md)
and [plans/2026-10-26-agent-resume-picker-design.md](plans/2026-10-26-agent-resume-picker-design.md).

### Keeping It On Upstream Merges

- Keep `capturesSession: true` on the hook commands that pass it: claude SessionStart and
  SessionEnd, codex SessionStart and SessionEnd, grok SessionStart, agy SessionStart (in the
  `*HookSettings.swift` files; `AgentHookSettingsCommand.compositeCommand` takes the flag). Other
  agents' hook bytes must stay unchanged.
- Keep the codex `SessionEnd` entry in `CodexHookSettings.swift`.
- Keep `agentSession` at every copy site of `TerminalContentState` (`recordedState(from:)`, the
  restored strip in `TerminalSurfaceRecipe`, `LayoutPersistence`) and in
  `LayoutPersistence.record(for:)`, which keeps the record and strips only `launch`. A copy that
  drops it loses the resume on the next save.
- Keep the `.appLaunched` concatenate in `AppFeature`: the launch liveness probe must finish
  before `.repositories(.task)` starts, or an attach makes every session look alive.
- Keep the claim on every first spawn: `TerminalContentBuilder` calls
  `TerminalSurfaceRecipe.agentResumeSeed`, which claims before it checks `.restored`, the setting
  and the record. The claim goes through the `claimAgentResume` closure wired in `supacodeApp` to
  `WorktreeTerminalManager.claimAgentResume` and `AgentResumeGate.claimOutcome`. Claiming only on a real
  inject would let a rebuilt content type the command into its live session.
- Keep the `landContentSnapshot(tabID:)` call in `handleUnexpectedZmxClose`
  (`WorktreeTerminalManager`), before `ContentRuntime.liveValue.remove`, so the rebuilt content
  starts from the live snapshot.
- Keep the two gate events in `WorktreeTerminalManager`: `captureLaunchSessionLiveness` emits
  `.agentResumeLivenessCaptured(liveSessionNames:)` once (nil when the probe failed or
  `zmxClient.executableURL()` is nil), and `claimAgentResume` emits `.agentResumeClaimed` only
  on a `.granted` `AgentResumeGate.claimOutcome`. Without them the reducer sees no pending pane,
  or keeps a stale row and marker.
- Keep the post-scope `Reduce` in `AppFeature.body` after the child scopes (next to
  `trackRecentTerminalAccess`). It calls `refreshAgentResume`, gated by
  `AppFeature.affectsAgentResume`. In `core` it would see a stale `isInitialLoadComplete` and
  stale layouts. A new `LayoutFeature.Action` that removes, renames or moves a tab, or re-mints
  the panes like `.convertMode`, needs a row in `affectsAgentResume` (it has a `default`, so the compiler does not catch a miss).
- Keep the `host(for:)` pre-step for `.wakeTabInBackground` (`handleManagementCommand` calls the
  private `WorktreeTerminalManager.wakeTabInBackground(_:in:)`), before `sendLayout(.wakeTab(id:))`, as
  `splitPane` does. It makes the host of a never-opened worktree exist before the `wakeTab`
  reducer runs.
- The new cases sit in exhaustive switches. A merge that adds or reorders cases there must keep
  them:
  - `TerminalClient.Event` (two events) and `AppFeature.Action` (picker and wake actions) in
    `AppFeature.Action.affectsWorktreeMenuSnapshot` in `WorktreeMenuSnapshot.swift` (all return false);
  - `.wakeTabInBackground` in the "not mine" lists of `handleSearchCommand` and
    `handleBindingActionCommand` (`WorktreeTerminalManager`);
  - `SidebarItemFeature.Action.pendingAgentResumeChanged` in `SidebarStructure`
    `cacheInvalidations` (returns `[]`);
  - `CommandPaletteItem.Kind.resumeAgentSessions` in `CommandPaletteItem` (`isGlobal`,
    `isRootAction`, shortcut), the kind lists and the delegate mapping of
    `CommandPaletteFeature`, and `CommandPaletteOverlayView` (badge, icon, help text);
  - `AppShortcutID.resumeAgentSessions` in the id lists, raw names, display name and
    `isReachableFromTerminal` list of `AppShortcuts.swift`.
- Keep ⌃⌘R free: if upstream takes it, move the resume shortcut.
- The suites `AgentResumePendingTests`, `AppFeatureAgentResumeTests`,
  `WorktreeTerminalManagerAgentResumeTests`, `AppFeatureAgentResumeWakeTests`,
  `WorktreeTerminalManagerWakeTests`, `TerminalsFeatureBackgroundWakeTests`,
  `AgentResumePickerFeatureTests`, `AppFeatureAgentResumePickerTests`,
  `AppFeatureAgentResumeMarkerTests`, `SidebarItemFeatureTests` and
  `TerminalSurfaceRecipeAgentResumeTests` fail if a merge breaks the resume picker.

## Remote Access From The Android App

The fork lets the personal Android app "Supacode Remote" (`github.com/idachev/supacode-remote`)
list the sidebar's sections and drive any terminal tab, shell or agent. Design:
`docs/plans/done/2026-11-03-remote-access-android-design.md`; wire protocol:
`docs/remote-access-protocol.md`.

- **Relay.** `remote-relay/` is a Cloudflare Worker + Durable Object on Ivan's personal account's
  `workers.dev` subdomain. Supacode connects out to `/host`, the phone to `/client`; nothing
  listens on the Mac. Setup, deploy, key rotation and the protections are in
  `docs/remote-access.md`. The relay URL and account ID are not in git: `wrangler.jsonc` is local
  (from `wrangler.example.jsonc`), and the URL lives in `~/.config/supacode/remote-access.json`.
- **Keys.** `remote-relay/scripts/gen-keys.mjs` writes the keys to `~/.config/supacode/` (0600)
  and prints only their hashes, which are the Worker secrets. Rotation steps:
  `docs/remote-access.md` → "Rotate the keys".
- **Host.** `supacode/Features/RemoteAccess/` starts at launch when the config file says
  `"enabled": true` (never inside a test process). It reads the sidebar structure, layouts and
  `TerminalTabChrome`; it adds no state to `LayoutFeature`.
- **Terminal size stays the Mac's.** The host is a passive zmx client: `Capture` for the current
  screen, broadcast `Output` after it, input with `Send`. It never sends `Init`, `Input` or `Resize`,
  so the phone never becomes the zmx leader and never resizes the PTY. The phone renders the Mac's
  columns × rows and zooms.
- **Suggestions.** `RemoteSuggestionRunner` runs `claude -p --model claude-sonnet-5-5` in a login
  shell with hooks, MCP, slash commands and tools off, over the last 80 plain lines. The phone only
  fills its input field with a suggestion.
- **Images.** `image.paste` saves an image from the phone under
  `~/Library/Caches/app.supabit.supacode/remote-images` (0600, deleted after 7 days) and types its
  path into the terminal (`RemoteImagePaste.swift`; spec
  `docs/plans/done/2026-12-18-remote-image-paste-design.md`). The path goes as a bracketed paste when the
  program turned that mode on, which the host follows from the terminal's output: without the
  markers the agents leave it as text. The tab's agent list does not decide it, because Codex is not
  listed before its first prompt. Not for ssh worktrees, whose agent cannot read the Mac's files.
- **Several terminals and the layout** (plan `docs/plans/done/2026-11-17-remote-client-host.md`). `hello`
  lists `caps`; `attach` with `keep` holds up to 16 terminals per connection
  (`RemoteAttachPolicy.swift`); `list` carries each worktree's `layout`
  (`RemoteLayoutBuilder.swift`); `watch` pushes `list` on a change, titles at most every 2 s
  (`RemoteWatch.swift`); `tab.close`, `pane.split`, `pane.close` and `tab.new` with `paneId` act
  without a confirmation on the Mac (`RemoteLayoutActions.swift`); `resize` with `hold` gives a size
  one owner and keeps it 30 s after a lost connection (`RemoteGridHolds.swift`). The router is
  `RemoteHostRouter.swift`, the Mac side `RemoteSnapshotSource.swift`.
- **`exit` closes the tab.** A tab the Mac does not show (hibernated, or not started since launch)
  has no Ghostty surface, and the phone reads its zmx socket directly. When the daemon closes the
  phone's stream (`ZmxRemoteStream` `.sessionEnded`) and the socket is gone, the router closes the
  tab through `WorktreeTerminalManager.closeTabOfEndedSession`; a tab the Mac shows closes through
  its surface as upstream does. Sessions that Terminate All ends keep their tabs (30 s mark). An
  `exit` in a hidden tab with no client attached is still not seen.
- **Pinned grid.** A held size is a pinned grid: `GhosttySurfaceView.pinGrid` / `unpinGrid` hold
  exactly that grid across layout passes, window moves and a font size change, and
  `TerminalContent.pinGrid` (`Features/Terminal/Content/TabContent.swift`) keeps the pin across
  hibernate and wake. Without a pin the surface follows its pane as upstream does.

### How to verify

Run the phone simulator from `remote-relay/` or the Android app. Every mode prints each frame as one
JSON line. Only the host names and the LAN details are redacted, so the output is not safe to share
as is: `list` carries worktree paths (with the user name), repository and branch names and tab
titles, and `OUT-TEXT` prints terminal text.

- `node scripts/phone-sim.mjs [--host <hostId>]`: `CAPS` and each worktree's `LAYOUT`; without
  `--host` only the relay's host list.
- `--watch <seconds>`, `<contentId> attach`, `<contentA> <contentB> attach2`,
  `<contentId> rate <seconds>` (out frames and bytes per second), `<contentId> hold <cols> <rows>`
  (waits for Enter), `<contentId> image <file>`, `<tabId> tab-close`,
  `<paneId> pane-split <horizontal|vertical>`, `<paneId> pane-close`.

An isolated second Supacode for tests needs
`CFFIXED_USER_HOME=<dir>` and `ZMX_DIR=<short dir>`; `HOME` alone is ignored by Foundation, and
without both the second instance shares `~/.supacode` state and zmx sessions with the real app.
They do not isolate `UserDefaults`: the sidebar order, pins, the last Remote Mac and window frames are
still the real app's. Run a copy of the app with its own bundle id (`PlistBuddy -c "Set
:CFBundleIdentifier test.<name>"`, then `codesign --force --deep -s -`), and delete that domain after.
Only the installed app hosts remote access; a build run from DerivedData needs
`SUPACODE_REMOTE_ACCESS=1` (and then takes the relay's host slot from the installed app), plus
`SUPACODE_REMOTE_HOST_ID=<id>` to get its own slot. Two traps when it is started from a Supacode
terminal:

- Start it from an empty environment (`env -i HOME=… PATH=… open -n -g <app> --env …`); `open`
  passes the caller's environment on. An inherited `ZMX_SESSION` makes its zmx "switch session"
  instead of starting one, so no terminal of the second instance ever starts.
- Started this way it may open no main window, and its terminals then never start. A second
  `open -g <app>` (a reopen) opens the window.
- Its zmx sessions outlive it: after quitting it, stop the `zmx` processes on its `ZMX_DIR`
  (`lsof +D <dir>`) and delete the directory.

### Keeping It On Upstream Merges

- The fork-only files are `supacode/Features/RemoteAccess/*`, `remote-relay/*`, `docs/remote-access*.md`, the
  `remoteAccessHost` lines in `supacode/App/supacodeApp.swift`, `TerminalContent.gridSize` and the
  `maxPayloadSize` init of `ZmxIPCFrameDecoder`, and the pinned grid: `pinGrid` / `unpinGrid` /
  `pinnedGrid` in `GhosttySurfaceView` (with the pinned hold of its requested-grid state) and in
  `TerminalContent`.
- The suites that guard them: `RemoteAccessAttachTests`, `RemoteAccessLayoutTests`,
  `RemoteAccessWatchTests`, `RemoteAccessLayoutActionTests`, `RemoteAccessGridHoldTests`,
  `RemoteAccessResizeTests`, `RemoteAccessImagePasteTests`, `RemoteAccessProtocolTests` and, for the
  pinned grid, `GhosttySurfaceViewTests` and `TerminalRenderingPolicyTests`. A merge that touches
  `GhosttySurfaceView` layout or hibernation must keep them green.
- If upstream changes the zmx IPC tags (`ThirdParty/zmx/src/ipc.zig`: `Send` 18, `Capture` 22) or
  the `supa-<content-uuid>` session name, `ZmxRemoteStreamTests` and `RemoteAccessProtocolTests`
  must be updated with them.

## Remote Client Window

File ▸ **Open Remote Mac…** (⌃⌘O) opens a "Remote Mac" window that shows another Mac's Supacode: its
sidebar, tabs and splits, each pane a real Ghostty terminal. Each Mac gets its own window. It is the
reverse of "Remote Access From The Android App": the same relay, protocol and keys, with this Mac as
the client. Design: `docs/plans/done/2026-11-17-remote-client-design.md`; plan:
`docs/plans/done/2026-11-17-remote-client-app.md`; how to use it: `docs/remote-access.md` → "Use another
Mac from Supacode".

- **Fork-only code.** `supacode/Features/RemoteClient/` (the TCA feature `RemoteClientFeature`, the
  connection `RemoteClientConnection` and its sockets, the layout projection, the window views and
  the notifier) and `supacode-cli/Commands/RemotePipeCommand.swift`.
- **One window per Mac.** The scene is a `WindowGroup` keyed by `RemoteClientWindowValue` (the
  Mac's host id; nil: a new window with the picker). Each window owns its store, its
  `RemoteClientSession` (connection, contents, `ContentRuntime`) and its awaiting tracker.
  `RemoteClientWindowRegistry` knows every open window: a window claims its Mac there, so no Mac
  is open twice; the menu, the picker and a notification tap bring that Mac's window forward
  instead. Closing a window closes only its session; quitting closes every session
  (`applicationWillTerminate` → `closeAll()`). On an old relay (no host list) "Open Remote Mac…"
  brings the window on it forward instead of a second one for the same Mac. A notification tap
  before any view installed the opener is parked and opens once the opener is set.
- **A remote tab is a local surface.** Its Ghostty child process is the hidden command
  `supacode remote-pipe <pipe key>`, which copies bytes between the terminal and the app over a
  private unix socket (`RemotePipeServer`). One server serves every window (`RemotePipeRouter`):
  the pipe key is `<window prefix>.<content id>`, so two Macs that use the same content id never
  share a pipe. The app owns the relay or LAN connection; the child holds no key and no address.
- **Two paths.** The relay (`URLSessionWebSocketTask`, because it exposes the HTTP status of a
  refused upgrade: 401 / 403) and the LAN shortcut (`NWConnection`, with the certificate pin
  checked in the verify block). The LAN path takes the traffic when it opens and the relay stays
  as a pinged fallback; the window title shows which one is in use.
- **Layout state stays out of `LayoutFeature`.** The remote layout is a projection
  (`RemoteLayoutProjection`) of the host's `list`, kept in `RemoteClientFeature`; nothing remote
  is added to the local layout reducer.
- **Sidebar edits.** Groups, the order of repositories and worktrees, and pins are the host's: the
  window sends a `RemoteSidebarEdit` (`Features/RemoteAccess/RemoteSidebarEdit.swift`, one
  definition of the wire format for both ends) and the host runs the actions its own sidebar sends
  (`RemoteSidebarEditPlan.swift`), after checks, because those actions drop a bad edit silently. The
  window's drag rules (`RemoteSidebarModel.sectionMove`) follow `SidebarStructure.nativeGroupDrop` and
  `nativeRepositoryDrop`: change them together. Only a group's collapsed state is the window's own.
- **The size follows the window.** The local surface always shows the remote grid, pinned with
  `pinGrid` ("Pinned grid" above), and sits at the top left of its pane. When the grid that fits the
  pane changes and holds for 200 ms, the client asks the host to make it the remote grid (`resize`
  with `hold`); `onPaneGridMeasured` on `GhosttySurfaceView` reports the fitting grid. Known limit:
  while a grid is pinned, `GridCap.fitting` can estimate one cell too few, never too many.

### Upstream files it touches

Each is a small change; keep it on a merge.

| File | Change | Why |
| --- | --- | --- |
| `supacode/App/supacodeApp.swift` | The `WindowGroup("Remote Mac", id: WindowID.remoteClient, for: RemoteClientWindowValue.self)` scene with `.commandsRemoved()`, and `RemoteClientCommands()`. `RemoteClientWindowOpenerInstaller()` in the main window's `.background`, next to `GlobalHotkeyInstaller`. `applicationWillTerminate` calls `RemoteClientWindowRegistry.shared.closeAll()`. The notification tap handler first offers a `remote-client` URL to `RemoteClientNotificationRouter.shared`; every other URL goes on as before. Edit ▸ Go to Worktree and Command Palette moved, unchanged, into `CommandPaletteCommands` (`supacode/Commands/CommandPaletteCommands.swift`, a fork-only file), which disables both while the `remoteWorktreeMenu` focused value is present; with no remote window key they work as before. | The windows (one per Mac), the menu item, `.commandsRemoved()` because a `WindowGroup` brings its own File ▸ Close (⌘W, `performClose:`) and Close All, which displaced the app's Close Tab group so ⌘W closed the window on every layout (owner rule R32), opening a window from a notification tap, closing every session on quit, the tap of an "agent is waiting" notification, and the main window's palette never opening from a key remote window |
| `supacode/App/WindowID.swift` | `WindowID.remoteClient`. | The window's id |
| `supacode-cli/SupacodeCLI.swift` | Registers `RemotePipeCommand`. | The surface's child process |
| `supacode/Infrastructure/Ghostty/GhosttySurfaceView.swift` | `onPaneGridMeasured` (called after every layout push in a window) and `GridCap.fitting`. `forwardableMenuItem` skips hidden items (and hidden submenus) unless they allow their key equivalent when hidden, and prefers the first enabled match (enabled and with an action) over an earlier disabled one; with no enabled match it still returns the first visible match. No `menu.update()` in the scan (cb5670f8). `dispatchForwardableChord`'s direct fire first calls the item's menu delegate `menuNeedsUpdate(_:)` (where SwiftUI fills its command items with the current focused actions, as AppKit's own path does) and `update()`, then resolves the chord again (`refreshedItem`). | A remote tab asks its host for the grid that fits its pane. The Cyrillic scan fires the item it finds directly, so it must pick what AppKit's native path would pick (R32), and from an up-to-date menu: a stale SwiftUI item ran another window's action (⌘W into the main window, ⌘D with a closed pane's id, ХП1) |
| `supacode/Commands/WindowCommands.swift` | Close Tab / Close Terminal always holds ⌘W and is always enabled; its action is `WindowCommands.performCloseTab` (a key utility window, `isUtilityWindow`: Settings, a reference or any panel such as About, closes itself; else the enabled `closeTabAction`, else a key `PaneWindow`'s `closeSelectedTab`, else nothing). Close Window holds ⇧⌘W (`closeWindowShortcut`); its click is unchanged. | Owner rule R32: ⌘W only ever closes a tab or pane, never a window with terminals, and its shortcut no longer moves between two items; utility windows close on ⌘W as in other Mac apps (РШ3) |
| `SupacodeSettingsShared/App/AppShortcutOverride.swift` | `appKitReservedDisplayStrings` adds `⌘⇧W`. | The shortcut recorder refuses Close Window's chord, as it does ⌘W |
| `supacode/Features/Terminal/Views/LayoutContentView.swift` | `ContentHostView` is `internal` (access only). | The remote layout view hosts surfaces the same way |
| `supacode/Features/Repositories/Views/RepositoryGroupControls.swift` | `RepositoryGroupPickerMenu` holds the body of `RepositoryGroupAssignmentMenu` over given groups. `RepositoryGroupHeader` and `RepositoryGroupDragItem` have an optional `hostID` (nil: this Mac), and a header takes only drops with its own; its optional `moveAll` replaces the local Move All. | The remote sidebar uses the same group controls; two Macs can hold a repository at the same path, so a drag from one window must not change the other |
| `supacode/Features/Repositories/BusinessLogic/SidebarStructure.swift` | `displayRepositoryIDs`: every repository in display order. `sidebarRowIDs(of:)`: the rows of one repository. | The order of the repositories and rows inside a collapsed group in the remote `list` |
| `supacode/Features/Repositories/Views/SidebarItemView.swift` | `TitleView` and `IconContent` are `internal` (access only). | The remote sidebar draws the same row title and icon |
| `supacode/Commands/TerminalCommands.swift` | Select Tab 1-9 / Previous / Next read an optional `remoteTabSelectionAction` focused value and call it when it is enabled. | While the remote window is key, the tab keys act on the remote Mac |
| `supacode/Commands/WorktreeCommands.swift` | The Worktrees menu reads the optional `remoteWorktreeMenu` focused value: New, Refresh, Select Next / Previous and the slot items go to the remote window; items with no remote meaning are disabled. File ▸ Add Repository and Clone are disabled. | Same, for the worktree menu |
| `SupacodeSettingsShared/Clients/Notifications/SystemNotificationClient.swift` | `post(identifier, …)` and `remove(identifiers)`; `send` and `post` share one `deliver`. | A notification per remote tab that a newer one replaces and a tab change can remove |
| `supacode/Features/Terminal/Reducer/LayoutFeature.swift` | The private `closeWouldInterrupt` calls `ContentRuntime.closeWouldInterrupt` (`supacode/Features/Terminal/Content/ContentRuntime+CloseConfirmation.swift`, a fork-only file) instead of holding the rule inline; the rule is unchanged. | The remote list's tab `busy` uses the same rule, so a remote Close Tab asks exactly when the Mac would (ПМ11) |

`TabContent.swift` is not touched by this feature (the pinned grid in it belongs to the host side).
The terminal menu (⌘T, ⌘W, splits, zoom) reaches the remote window through the existing focused
actions (`newTerminalAction`, `closeTabAction`, `splitTerminalAction`, `toggleSplitZoomAction`,
`filterSidebarAction`), which the remote window publishes while it is key.

### Keeping It On Upstream Merges

- The fork-only files are `supacode/Features/RemoteClient/*`,
  `supacode/Commands/CommandPaletteCommands.swift` and `supacode-cli/Commands/RemotePipeCommand.swift`.
  If upstream changes Go to Worktree or Command Palette in `supacodeApp.swift`, carry the change
  into `CommandPaletteCommands`. The CLI keeps its own copy of the pipe's two
  variable names and header (it does not link the app module); `RemoteClientPipeTests` pins both.
- If upstream changes the focused actions of the terminal or worktree menu, keep the remote
  override: a remote `@FocusedValue` present and enabled wins, otherwise the local code runs as
  upstream does.
- If upstream makes `ContentHostView`, `TitleView` or `IconContent` `private` again, the remote
  window stops compiling: keep them `internal`.
- If upstream changes `SystemNotificationClient`, keep `post` and `remove`, and keep `send`
  delivering under a fresh UUID.
- The suites that guard it: `RemoteClientBannerTests`, `RemoteClientChoiceTests`,
  `RemoteClientConnectionTests`, `RemoteClientFeatureTests`, `RemoteClientGateTests`,
  `RemoteClientLayoutTests`, `RemoteClientModelsTests`, `RemoteClientPipeTests`,
  `RemoteClientQueryFilterTests`, `RemoteClientSessionTests`, `RemoteClientSidebarTests`,
  `RemoteClientSocketTests`, `RemoteClientTerminalTests`, `RemoteAccessSidebarEditTests` and `AppFeatureSystemNotificationTests`.
  A merge that touches `GhosttySurfaceView` layout must keep them and `GhosttySurfaceViewTests`
  green.
- The protocol is shared with the host (`docs/remote-access-protocol.md`) and with the Android app:
  a protocol change goes into the client models and `RemoteClientConnection.requiredCaps` too.

## Read Aloud

"Read Last Message" (⇧⌘L, the speaker button of a tab strip, File menu, command palette) speaks the last message of
the agent in a terminal. The same action stops it. Remote clients get the same through `speech.*`
(`docs/remote-access-protocol.md`, "speech"). Design: `docs/plans/2026-12-22-read-last-message-aloud-design.md`.

How it goes, all of it on the Mac that runs the agent (`supacode/Features/Speech/`):

1. `AgentSessionLocator` names the agent session: Claude's own `sessions/<pid>.json` for a process that holds the
   terminal, else the pane's stored `agentSession` when nothing contradicts it.
2. `LastAgentMessage` reads the end of the transcript, only the current turn. A turn without text is an error, never
   a reason to read an older one.
3. Without a readable session (ssh worktree, another agent) `ScreenMessage` asks Haiku for row numbers of the screen
   and cuts those rows out. The setting "Find messages on the screen" turns this off.
4. `SpeakableText` drops code, addresses, paths, hashes and square brackets (a tag in them would switch the voice).
   `MessageNarrator` asks Haiku what each code block and table holds, and only those blocks are replaced: the agent's own
   sentences are never the model's. Without an answer in 25 s code is only announced and a table is read row by row.
   The setting "Describe code and tables" turns this off.
5. `SpeechSynthesizer` makes parts in order through `SpeechHelper`, one process running `Resources/speech/speak.py`,
   and keeps them in `~/Library/Caches/<bundle id>/speech/` (7 days, 200 MB).

`SpeechControls.shared.service` is the one service; the remote router gets it as `RemoteSpeechSource`.

**The voice** (Settings → Developer → Read Aloud → Install) goes to `~/Library/Application Support/Supacode/speech/`:
the model files of a pinned revision, checked by SHA-256, and a Python environment made with `uv` from
`requirements.lock`. `speak.py` runs from the app bundle, so a change of it ships with the app. A change of the model
files or of the lock file needs a new `SpeechInstallation.version`. Make the lock file again with:

```bash
uv pip compile Resources/speech/requirements.in --generate-hashes --python-version 3.12 --python-platform aarch64-apple-darwin --only-binary :all: --no-header -o Resources/speech/requirements.lock
```

The voice is `VOICE` in `speak.py` (the third male one). The pace is the setting "Reading speed" (1 to 2, 1.65 by
default); the Mac makes the sound, so it holds for every client.

**Rules to keep:** nothing here may wake, type into or end a session; the text of a message is never logged, and the
helper's stderr is dropped because it may quote it.

### Keeping It On Upstream Merges

- Fork-only: `supacode/Features/Speech/*`, `Resources/speech/*`, `ModelCommandRunner.swift`, `RemoteSpeech.swift`,
  `RemoteSpeechReading.swift`, `ReadAloudSettingsSection.swift` and the `speech` lines in `scripts/embed-runtime-assets.sh`
  and `Project.swift`.
- Keep `hasAgent`, `hasAgentSession` and `speech` in `TerminalTabChrome`, with their writes in `AppFeature.writeAgentChrome`
  and `TerminalContent`; `speechPreparationEffect` in the `surfacesChanged` arm of `AppFeature`; and
  `SpeechControls.shared.start` in `supacodeApp`, before the remote host starts.
- The suites: `Speech*Tests`, `RemoteAccessSpeechTests`, `RemoteClientSpeechTests`.

## Focused Pane Border, Close Flash And Hidden-Pane Edges

- **Focused pane border (РС4).** When a window shows more than one pane (a split, not zoomed), the
  focused pane gets an accent border (`Color.accentColor`). One pane, a zoomed split or a pane
  window: no border (a zoomed split gets the edges toward hidden panes instead, РС7). Ghostty's unfocused-split dim stays as it is; the border is an overlay on top.
- **Close flash (РС5).** When a close asks first ("Close Tab?"), the border of the pane it is about
  flashes: two pulses before the dialog (about 0.56 s), three more while it shows, then it stays lit
  until the dialog closes. It flashes on a single pane and on an unfocused one too. With Reduce
  Motion there is no pulse and no delay: the border just stays lit while the dialog is up. A pane
  that is not on screen (a parked group, hidden by a zoom) does not flash and the dialog shows at once.
- **Keys during the hold (РС6).** While the dialog waits, a local key monitor swallows the
  holding window's key presses and their releases, so a reflexive Return never reaches the
  terminal (⌘W pressed again is swallowed too). It runs only during the hold (and until the
  swallowed keys' releases arrive) and never touches another window's keys
  (`PaneHighlight.HoldKeyFilter`). With Reduce Motion there is no hold, so nothing is swallowed.
- **Edges toward hidden panes (РС7).** A zoomed pane whose tab has other panes marks the edges
  behind which they wait: a faint accent line (1.5 pt, 55 %) with a 12 pt glow that fades into the
  pane, on every side where a split around the pane hides company (a | (b / c) zoomed on `b`: left
  and bottom). A side of only windowed panes gets no edge in the main window; the Remote Mac window
  counts every pane of the tree it receives. The flash wins over the edges; the focus border never
  meets them (it shows only when nothing is zoomed). View-only, an overlay like the border.
- **Both windows.** The main window reads `LayoutFeature.State.alertPaneID` and the alert's id; the
  Remote Mac window reads the pending Close Tab alert (`RemoteClientFeature.State.closeFlash`). Both
  are view-only: no reducer state or action is added, so `LayoutFeature` stays topology only. A pane
  window presents its own confirmation at once, without a flash.
- **Fork-only code.** `supacode/Features/Terminal/Views/PaneHighlight.swift` (the rule, the flash
  schedule, the hold's key filter, the hidden-pane edges with the `SplitTree` walker,
  `PaneHighlightBorder` and `paneCloseConfirmationAlert`), the remote tree's walker
  (`RemoteClientLayoutNode.steps(toPane:)` in `RemoteClientModels.swift`) and
  `supacode/Features/RemoteClient/RemoteClientFeature+CloseFlash.swift`. Tests: `PaneHighlightTests`
  and the "Close confirmation flash" cases of `RemoteClientLayoutTests`.

### Upstream files it touches

| File | Change | Why |
| --- | --- | --- |
| `supacode/Features/Terminal/Views/LayoutContentView.swift` | `PaneStripView` gets `showsFocusBorder`, `closeFlashID`, `hiddenPaneEdges` and `highlightBorder` (the `PaneHighlightBorder` built from them) and one `.overlay { highlightBorder }` on its stack. `isDimmed` is unchanged. | The border, the flash and the edges toward hidden panes on each pane |
| `supacode/Features/Terminal/Views/WorktreeLayoutView.swift` | `LayoutAlertHost` presents with `.paneCloseConfirmationAlert(…, heldAlertID:)` instead of `.alert(…)`; `heldAlertID` is the alert's id while its pane is on screen. | The dialog waits for the first pulses |

### Keeping It On Upstream Merges

- If upstream changes the alert host in `WorktreeLayoutView.swift`, keep the store-scoped alert
  going through `paneCloseConfirmationAlert`; with `heldAlertID` nil it behaves as `.alert(…)`.
- If upstream changes `PaneStripView`'s body, keep the `PaneHighlightBorder` overlay on the outer
  stack (an overlay, never a frame or padding change: that would resize the terminal grid).

## Shortcut Hints On ⌘ Or ⌃

- **Which hints (НП4).** Holding ⌘ or ⌃ shows every hint: `⌃1`…`⌃9` on the sidebar's worktree
  rows and `⌘1`…`⌘9` on the tabs Select Tab N picks. Upstream's `CommandKeyObserver` already
  treated ⌃ like ⌘; the fork adds the hold rule and the Remote Mac window.
- **Hold rule.** Upstream flips the hints on the instant the modifier goes down (#381 dropped its
  300 ms hold). ⌃C, ⌃R and ⌘C in a terminal then flashed them on every chord. The fork shows them
  only after ⌘ or ⌃ is held alone for 300 ms (`ShortcutHintHoldGate.holdDelay`). A key pressed
  with the modifier hides them at once, and they stay hidden until both ⌘ and ⌃ are released. The
  app becoming active with the modifier down (⌘⇥ into it) counts as a chord. The rule is a pure
  state machine (`supacode/App/ShortcutHintHoldGate.swift`); the observer runs the delay on an
  injected clock.
- **Remote Mac window.** The sidebar shows `⌃N` on row N of `RemoteClientFeature.State.sidebarRowIDs`,
  the order `selectWorktree(slot:)` picks from (`RemoteSidebarModel.shortcutHints`). The per-pane
  strip (`tabsPerSplit`) shows `⌘N` on the focused pane's tabs only; the `splitPerTab` group strip
  shows it on every group (`RemoteStripTab.shortcutHint`), the same picks as
  `RemoteLayoutProjection.target(of:)`. Both use the user's shortcut overrides; hover gives the
  slot to the close button, as on a local tab.
- **Fork-only code.** `supacode/App/ShortcutHintHoldGate.swift`, the remote views and models above.
  Tests: `ShortcutHintHoldGateTests` and the "Shortcut hints" cases of `RemoteClientSidebarTests`
  and `RemoteClientLayoutTests`.

### Upstream files it touches

| File | Change | Why |
| --- | --- | --- |
| `supacode/App/CommandKeyObserver.swift` | The monitor also takes `.keyDown`; `init(clock:)`; the flags, key and activation events go through `ShortcutHintHoldGate`, and `isPressed` is written only when it changes. `handleCommandKeyChange` and `handleKeyDown` are internal for the tests. | The hold rule |
| `supacode/App/supacodeApp.swift` | `.environment(commandKeyObserver)` on `RemoteClientWindowRoot` in the "Remote Mac" scene. | The remote strips and sidebar read the observer |

### Keeping It On Upstream Merges

- If upstream changes `CommandKeyObserver.handleCommandKeyChange`, keep the tab-hint re-resolve and
  route the flip through the gate (`startHold` + `applyHoldGate`), never `isPressed = isDown`.
- If upstream brings back its own hold delay, keep one of the two, not both.

## Ghostty Patches Against A Stuck Renderer

On 2026-12-22 one terminal's renderer thread got stuck in CoreVideo, the main thread waited for it
without a limit, and the whole app froze. Upstream Supacode has no such patches; the fork carries
them in `patches/ghostty/`, and `scripts/build-ghostty.sh` applies them.

| Patch | What it does | When it goes |
| --- | --- | --- |
| `renderer-display-link-main-thread.patch` | The unchanged diff of [ghostty-org/ghostty#14691](https://github.com/ghostty-org/ghostty/pull/14691) (`81598385d608`): the display link is started, stopped and moved to another display only on the main thread, so it cannot collide with CoreVideo's own stop and start | With the next upstream merge that brings Ghostty 1.4.0 (or any Ghostty that contains `81598385d608`) |
| `main-thread-never-blocks.patch` | Contains any other stuck thread. The main thread sends to a terminal's renderer, IO and search threads without waiting: what does not fit in the 64 slots goes to an overflow list. Closing a surface waits at most 2 s for its threads; then the surface is left in memory on purpose | Only when Ghostty itself stops waiting for its threads on the main thread. Refresh it on a Ghostty bump |

The first patch needs `ghostty_surface_free` to run on the main thread
(`GhosttySurfaceView.closeSurface` does that) and a main queue that keeps running.

What the overflow list keeps: only the newest focus, visibility, size, display and search match,
every font grid, config and search command, and everything written to the terminal (typed input, pastes, clipboard
replies) until 1 MiB is held. The write that crosses 1 MiB is kept whole; after it new writes are
dropped until the list is empty again. The log lines are in the subsystem `com.mitchellh.ghostty`:
`queue is full, holding messages`, `held messages are delivered`, `dropping input, receiver is
stuck`, `thread did not end in time` and `surface left behind`.

`scripts/build-ghostty.sh` undoes the patches last to first, and resets all patched files when a
killed build left them patched. What such a reset throws away is saved first in
`.build/ghostty/discarded-<time>.patch`.

To run Ghostty's own Zig tests, use a clone, so that a build cannot revert the patches under you:

```bash
git clone --shared ThirdParty/ghostty /tmp/ghostty-test
```

Apply `patches/ghostty/*.patch` there in name order, and run from the clone (`$REPO` is this repo):

```bash
DEVELOPER_DIR="$("$REPO/scripts/select-developer-dir.sh")" "$(cd "$REPO" && mise which zig)" build test -Dtest-filter="OverflowQueue" --cache-dir "$REPO/.build/ghostty/.zig-cache" --global-cache-dir "$REPO/.build/ghostty/.zig-global-cache" --summary all
```

Without `-Dtest-filter` the whole suite runs, in about 8 minutes. A test that logs with `log.err`
counts as failed there.

## Machine-Local Makefile Overrides (`Local.mk`)

The `Makefile` includes an optional, gitignored `Local.mk` from the repository root
(`-include $(CURRENT_MAKEFILE_DIR)/Local.mk`). Put settings there that belong to one machine
only, such as a signing identity. A missing `Local.mk` changes nothing.

### Stable Code Signing For Dev Builds

By default `make build-app` signs ad-hoc (Tuist sets `CODE_SIGN_IDENTITY = "-"` on the target).
macOS TCC identifies an ad-hoc app by the hash of each build, so every rebuild and install
loses the granted permissions (Accessibility, Screen Recording, Microphone and others).
Signing every build with the same certificate keeps them.

1. Create a self-signed code-signing certificate in the login keychain (Keychain Access →
   Certificate Assistant → Create a Certificate, type Code Signing), then find its SHA-1:

   ```bash
   security find-identity -v -p codesigning
   ```

2. Create `Local.mk` in the repository root:

   ```make
   build-app: XCODEBUILD_FLAGS += CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=<SHA-1> DEVELOPMENT_TEAM=
   ```

   The settings go on the `xcodebuild` command line, because a project-level xcconfig cannot
   override the target-level `CODE_SIGN_IDENTITY`. The target-specific variable reaches
   `build-app` and the targets that depend on it (`install-dev-build`, `run-app`); `make test`
   and `make archive` are not affected.

3. Run `make install-dev-build`. On the first signed build macOS asks whether `codesign` may
   use the key: choose **Always Allow**. Otherwise the build fails with `Error 65`, and
   xcbeautify hides the reason.

4. Check the installed app:

   ```bash
   codesign -dr - /Applications/supacode.app
   ```

   Expect `designated => identifier "app.supabit.supacode" and certificate leaf = H"..."` and
   no `adhoc` in `codesign -dv --verbose=2 /Applications/supacode.app`. Entitlements and the
   hardened runtime come from the target, so they stay the same.

macOS may ask for the permissions once more after the first signed install. Later rebuilds
keep them. A build from the Xcode GUI or a plain `xcodebuild` without these flags is still
signed ad-hoc.

## License

The fork as a whole stays under the upstream FSL-1.1-ALv2 (the root `LICENSE`, unchanged). The
fork-only parts that contain no upstream code are under the MIT License:

- `remote-relay/` (the relay Worker; see `remote-relay/LICENSE`)
- the protocol spec `docs/remote-access-protocol.md`

The Android client ("Supacode Remote") is a separate MIT repository. The Swift host code in
`supacode/Features/RemoteAccess/` stays under the root `LICENSE`, because it builds on the FSL app.
