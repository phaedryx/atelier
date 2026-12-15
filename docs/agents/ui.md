# Views, data flow and the command palette

Where state lives, what redraws, the palette's three availability cases, and the
keyboard shortcut tables that have to be reconciled by hand.

### Data flow
- **Projects/workstreams** stored in UserDefaults (`atelier.projects`), accessed via `ProjectStore`. Wrapped in `ProjectList: ObservableObject` for reference-type semantics.
- **Settings** use `@AppStorage` (UserDefaults), keyed as `atelier.*`
- **Terminal surfaces** cached in `TerminalSurfaceCache` (keyed by UUID)
- **A terminal surface takes the keyboard on attach and nowhere else**
  (`TerminalFocusPolicy`, `TerminalView.requestFocusOnAttach`).
  `TerminalSurfaceView.updateNSView` runs on every geometry change and every
  `surfaceCache` publish — a respawn in *any* workstream, a retry, a verification
  start — and it used to call `makeFirstResponder` on each, so typing in the
  palette or a sidebar rename jumped into Claude's input. That loop was also an
  accidental *retry*, and two things leaned on it, so the attach claim now
  carries both explicitly: with no window yet (launch, a new workstream) it stays
  pending and `viewDidMoveToWindow` resolves it; and the palette's dismissal no
  longer restores the old responder over a claim, or to a terminal a tab switch
  detached (`CommandPaletteView.shouldRestoreResponder`). A *fresh* container (a
  tab or workstream switch) claims even from a text field, because a palette
  command's switch happens while the palette's field has the keyboard; a
  *replacement* (respawn, retry) yields to one. `isFocused` is `true` for the
  agent and terminal tabs and `false` for Execution's process-compose terminal,
  which never claims — do not drop the parameter. An explicit ask — ⌘↩, a sidebar
  row click — goes through `.focusAgent`, whose receiver claims the agent surface
  itself, because with Agent already active nothing attaches.
- **`TerminalView.workstreamID` is a *surface* id**, and only the Coding Agent tab's is also a
  workstream id — every other surface is `derivedUUID(from: workstreamID, salt:)`.
  `.terminalTitleChanged` posts that field and its receiver keys tab titles by surface id, so the
  name is wrong and the meaning is load-bearing: do not repurpose it. `.terminalActivity` needs the
  other thing, because **both** its receivers key by workstream id — `ProjectSidebar`'s Recent
  ordering and `TerminalContainerView`'s worktree-state refresh — so posting the field meant
  nothing but the Coding Agent tab ever counted as activity, and an hour's work in a terminal tab
  moved no row and refreshed no quick-action state. `TerminalSurfaceCache.workstreamID(owningSurface:)`
  resolves it at post time, through `TerminalView.activityOwner`, and resolving *there* rather than
  recording an owner at creation is what makes it hold for surfaces this file does not create —
  `open_agent_tab`'s terminal tab has no view at all. A derivation cannot be inverted, so it asks the
  three things that hold a surface: a workstream's own id, a terminal tab, and a run session's
  current generation. An unclaimed surface falls back to the surface id, which is what the receivers
  already ignore — and is what keeps the agent surface reporting before its `WorkspaceModel` exists.
- **Git repo info** cached in `AppEnvironment`, refreshed async every 15s
- **What is known about a worktree is one value, `Worktree.Facts`**, keyed by worktree path
  and read through `AppEnvironment.facts(for:)`. It replaced five path-keyed dictionaries —
  branch, path validity, task description, Shortcut story id, active port — plus
  `Worktree.State`, each with its own accessor, and the older accessors survive as thin
  wrappers over it so the defaults they encode (an unswept path is *valid*) stay in one place.
  Three things about it are load-bearing:
  - **Two facts deliberately stayed out.** A **pull request** is a *branch* fact and stays in
    `githubBranchPRCache` keyed `"dir|branch"`, because `ProjectOverviewView`'s worktree list
    renders a PR badge for worktrees that are not workstreams at all — rows fed by
    `listWorktreesWithInfo`, which a cache filled from `project.workstreams` can never cover.
    `AppEnvironment.pullRequest(forWorktree:in:)` is the one place the two lookups are
    composed; it replaced `branch.flatMap { appEnv.githubPR(for: dir, branch: $0) }` written
    out verbatim at six call sites. `hasGitHubRemote` and the GitHub browser URL are **project**
    facts keyed by `directory`, for the reason the sidebar's branch button already documents.
  - **The sweep folds rather than assigns.** `Worktree.Facts.applying(_:to:)` is pure and is the
    only place each field's carry-forward rule is written down, because the six caches it
    replaced disagreed: four were `merge`d and two were assigned wholesale. `shortcutStoryID`
    appears nowhere in `Swept` — no sweep can learn it, `ContentView.syncShortcutStoryIDs`
    writes it — so it survives only by being carried, and an assignment would have dropped
    every workstream's story on the next tick. Paths the sweep did not visit are kept, never
    pruned: a sweep carries the project snapshot it started with, so a workstream created while
    it was in flight is not in it.
  - **`Facts` is `Equatable` and the sweep compares before publishing.** `commitChanges` sends
    `objectWillChange` as its *first* act, so a guard inside it publishes anyway; the sweep runs
    every fifteen seconds and almost always finds nothing moved, so an unconditional publish
    redrew every row in the app on a timer. `mutateFacts` applies the same rule to the
    single-field writers — `refreshBranchName` off the HeadWatcher, `refreshWorktreeState`,
    `registerShortcutStory`.
  Dirtiness rides in as a **tri-state** (`Worktree.Cleanliness`), taken from the `repoInfo` the
  sweep already ran and threw away. That is what let `WorkstreamInfoView` stop shelling out for
  its own branch and dirtiness into view-local `@State` — a second, quietly divergent copy of
  both — and it stopped that tab rendering a green "Clean" for a `git status` that never ran.
  Its appearance still probes, through `refreshGitFacts(for:)` — `refreshBranchName`'s wider
  sibling, and deliberately not what the HeadWatcher calls.
- **Branch renames** land immediately: `Worktree.HeadWatcher` watches each worktree's resolved
  git directory (the one holding `HEAD`, which for a linked worktree is *not* `<worktree>/.git`)
  and fires a debounced callback, which re-reads that one branch via
  `AppEnvironment.refreshBranchName(for:)`. The 15s poll stays as the backstop; the watcher only
  makes the common case instant. The callback fires on any git activity in the worktree, so
  anything hung off it must stay cheap and no-op when the branch has not changed.
- **Blocked-agent notification**: `Workstream.AgentStateTracker` posts
  `.agentBlockedOnPermission` / `.agentPermissionResolved` on the *edges* into and out of
  `.needsAttention(.permission)` — an edge because Claude's `Notification` hook repeats while one
  prompt sits unanswered. `ContentView` receives them, because the banner needs the workstream's
  name and the current selection and the tracker knows workstreams only by id; a closure
  installed from there would capture a stale snapshot of both.
  `Workstream.PermissionNotifier` decides whether to show (suppressed only when the workstream is
  selected *and* the app is frontmost), keys the request by the workstream's UUID so a second
  prompt replaces the banner rather than stacking one, and withdraws it when the block clears.
  Clicking it goes back through `AppDelegate`'s `didReceive` as `.focusWorkstream`, which selects
  that workstream. Gated by `atelier.notifyOnPermission`, which **defaults on**.
- **Tool detection** runs at startup in `AppEnvironment.refresh()`, and `ToolStatus`,
  `BinaryStatus` and `AppInfo` live in `Sources/Models/ToolStatus.swift`. They spawn child
  processes and `AppEnvironment`, `OnboardingView`, `TerminalContainerView` and the IPC layer
  all read them, so they are model types; they sat in `SettingsView.swift` because Settings was
  the first thing to render them. `ToolRow` and `PrerequisiteRow` are the two views that do,
  and **both resolve the auth dot through `ToolRow.authenticationDotColor`** rather than
  re-deriving it — `ghAuthDetail` is display-only and free to be reworded, and each view in
  turn shipped a `detail != "Not authenticated"` comparison that turned the dot green for an
  unauthenticated `gh`. The process-compose row is fed by
  `ProcessCompose.Settings.resolveBinary()` and never by `ToolStatus.findBinary`, for the
  reason **Detected Tools** gives at length in `docs/agents/execution-and-config.md`.
- **External editors and terminals** are `ExternalApp`: a catalog of bundle ids per kind,
  detected once in `AppEnvironment.refresh()` (`installedEditors`, `installedTerminals`), and
  one default per kind under `atelier.defaultEditor` / `atelier.defaultTerminal` — the
  latter's spelling predates the type and is kept so nobody's choice resets. The default
  **resolves** rather than being seeded: a stored id that is still installed, else the first
  installed in catalog order, else nothing. Both Settings pickers bind to that resolution, which
  is why the `.onAppear` that used to seed `atelier.defaultTerminal` on any Settings visit is
  gone — and why an uninstalled default shows its replacement instead of a blank picker. Editor
  affordances are omitted when no editor is installed; terminal ones never are, because Apple
  Terminal is always there. **A wrong bundle id fails silently** — the app is simply never
  listed, indistinguishable from not installed — so check a new catalog entry against a real
  install with `osascript -e 'id of app "<Name>"'` before adding it.
  `OpenInAppMenuItems` / `OpenWithMenu` (`Sources/Views/OpenInAppMenu.swift`) are the
  context-menu items and the "Open With" picker, and take the installed lists as a parameter
  rather than reading `AppEnvironment` from inside a `.contextMenu` — picking an app opens it *and* makes it that
  kind's default. Plain opens re-detect at click time, so they work before startup detection
  has landed.
- **Sidebar state** (selection, expanded sections) stored in UserDefaults (`atelier.selection`, `atelier.expandedProjects`)
- **No sidebar row is ever resolved by position.** `ProjectSidebar` caches a sort
  order per project (`cachedSortedWorkstreamIDs`) and a project order
  (`cachedSortedIDs`), and both are **one frame behind by construction**: they are
  refilled from `onChange`, which runs after the body that already saw the mutated
  `projects`. Every add, remove, purge and project deletion therefore renders once
  against a cache that disagrees with the model.
  That was survivable until the cache was also used to resolve *content*. A
  `[workstreamID: (projectIndex, workstreamIndex)]` pair — rebuilt beside the sort
  order, so stale in lockstep with it — meant a row keyed by a purged id indexed
  into the slot that id used to occupy and rendered **whichever workstream had
  shifted into it**, tagging itself `.workstream(thatOtherID)`. The ForEach key and
  the `.tag` were different values, and two rows ended up carrying the same tag.
  `List(selection:)` does not survive that: both rows highlight, and clicking a third
  row hands the selection straight back to the stale twin — a phantom duplicate row
  that steals focus. Because the pair was global, a stale `projectIndex` could also
  make one project's group render another project's workstreams while that project
  rendered them too.
  The rule now is that the caches supply **order and nothing else**.
  `sidebarRowOrder(cached:actual:)` reconciles membership against the live ids on
  every render — dropping ids the model no longer has, appending ids the cache has
  not seen yet — and rows resolve their workstream by id out of the `Project` value
  their own group was built from. The key, the content and the tag are then the same
  id by construction, and the emitted ids are duplicate-free, so two rows cannot
  share a tag no matter how stale the cache is. The index pair is gone; do not add
  one back, and do not "fix" a staleness symptom by adding another `onChange`
  trigger — the one-frame window is not closable from there.
  Two related traps went with it. `projectBinding(for:)` returned
  `Project(name: "", directory: "")` for an unknown id — a **fresh UUID on every
  evaluation**, so the row's `.tag` changed identity each render; an unknown id now
  emits no row. And `.terminalActivity` wrote `lastAccessedAt` through the same
  positional pair, which meant a stale pair silently stamped the *wrong*
  workstream's timestamp and reordered the sidebar around it.
- **Process-compose approval is gone**, with `ScriptTrust` and `ConfigApprovalView`.
  `atelier.approvedConfigFiles` held a SHA-256 of every repository-provided file a config would
  load, keyed by project directory, and gated `bootstrap` and `dispose`. It gated the two
  work-tree tiers of `ProcessCompose.Config.locate`, and went when they did: the config is
  `execution.process-compose.yaml` in the **project directory** and nowhere else, so it cannot
  have arrived with a clone and there is nothing left to approve. Do not reintroduce the key,
  do not read a stale copy as meaning anything, and do not add a gate back without first
  putting a work-tree tier back in `locate` — location is the whole of the trust decision
- **Verification** keeps **one** per-workstream key, `atelier.verifyChecks.<workstreamID>`:
  one blob keyed by check name, carrying each check's latest verdict, duration, stamp and
  run id. A run started for one check contains only that check, so rows read off a run's
  own list lost every other check's verdict the moment a single row's Run was pressed —
  which is why the record, not the run, is what a row renders.
  `atelier.verifyRun.<workstreamID>` is **gone**, with `Verification.Store`. Runs live in
  the runner's memory for the session: what persisting one bought was resolving a run id
  across a restart, and a check's *output* — the thing that made that worth doing — now
  lives in a terminal surface that does not survive a restart either.
  `atelier.verifySelection.<workstreamID>` is **gone** too, with the checklist it served.
  Do not reintroduce either, and do not read a stale copy as meaning anything.
- **`atelier.processSelection.<id>` carries three states, not two**, and the encoding is
  `ProcessSelection`: **key absent** means all, **key present holding an empty
  array** means *nothing selected*, and names mean that subset. Two were not
  enough because `PhaseRunner` reads an empty name list as *start everything* —
  `up -n execute` with no names runs the whole namespace — so a stored empty
  selection read back as "all": every checkbox re-checked itself and Start ran
  everything, the opposite of what was asked. That was first patched by refusing
  the click, disabling the last checked box, which left a checkbox dimmed for a
  reason nothing on the pane gave. Now the box can be unchecked and the
  **button** is what goes quiet — Start is disabled, with a line beside it
  saying why. Verification has no checklist, no selection, no Run all and no top-bar
  Stop: every row carries its own run/re-run/stop button, gated on whether *that check*
  is running. `ProcessSelection.namesToRun` is where
  the distinction stops being losable: `.all` gives `[]` and `.nothing` gives
  **nil**, so a caller cannot flatten them without the compiler objecting. No
  migration was needed, because the empty case used to *remove* the key.

### The command palette, and what a missing row means

`PaletteCommand.availability` returns **three** cases, not two: `.available`,
`.hidden`, and `.disabled(reason)`. The `isAvailable:` initializer is sugar over the
first two and is what nearly every built-in uses — a command for a surface that is not
on screen (Save, with no editor) has nothing to explain. `.disabled` is for a command
the user is deliberately reaching for, refused by a condition they can act on: the
Coding Agent is mid-turn, `gh` is not installed. `CommandRegistry.search` drops
`.hidden` and keeps `.disabled` **below every runnable result**, whatever it scores,
and `runSelected` refuses it *without dismissing* — the palette stays up with the
reason on screen, which is the whole point of listing it.

**The row itself is never `.disabled()`, and that is the invariant to keep.** The
palette and the editor's ⌘P file finder share one `FilterResultList` — a
`List(selection:)` keyed on the item's id, rows as real `Button`s — and a `List` row
marked `.disabled()` may stop being selectable at all, which would take away the only
way to reach a refused row and read why. So the refusal stays in one place at the
consumer, `CommandPaletteView.run`, and the reason reaches VoiceOver as an
`.accessibilityHint` instead. The row's `Button` also sets the selection *before*
activating, because a `Button` filling a `List` row swallows the click the list would
otherwise have selected with.

**Selection is an id, never an index**, in both surfaces: `results` is recomputed on
every keystroke, and an index into an array that no longer exists is how the finder's
lazy container ended up with two competing identity systems and desynced rendering.
`neighbouringSelection(from:in:delta:)` is the one place the arrows are resolved — it
clamps at both ends rather than wrapping, and treats an id the results no longer
contain as no selection. Focus stays in the filter field, so the arrows are read there
with `.onKeyPress` and the list is `.focusable(false)`; the finder is the exception
only in *how* — its query and arrows come from an `NSEvent` local monitor, with the
field as pure display. `FilterResultList` deliberately draws **no** empty state,
because the finder distinguishes three (scanning, no match, nothing typed yet) and a
component owning one would collapse them.

**That distinction exists because of the stored prompts.** They were `.hidden`
whenever `PromptInjector` would refuse, which is the common case — an agent is mid-turn
most of the time you reach for a prompt — so the palette simply came up shorter, with
nothing to say why. Worse, `surfaceStates` has **no decay path**: the only things that
move a surface off `.working` are `agentIdle`, `agentSessionStarted` and
`agentSessionEnded`, and `sweepForStalls` writes `rosters` and the workstream-level
`states` without ever touching it. So a `Stop` that is lost or never sent — and
`atelier-hook` fails silently by construction, `curl --max-time 1` — is unrecoverable
for the session: the surface reads `.working` until the agent restarts, and every
stored prompt was gone with it. Do not put the gate back as a hide.

**`PromptInjector.deliverability` is the one decision, and `channelDown` masks
`.working` and `.stalled` — nothing else.** That is the same rule `AgentStatusLabel`
applies to the sidebar's status word, for the same reason: both states are held up by
the *continued arrival* of hook events, and neither survives learning that the app has
stopped hearing. `.needsAttention(.permission)` is deliberately **not** masked — it is a
positive fact a delivered hook established, and typing there answers the prompt.
`ChangesView.submitBlocker` routes through the same function rather than re-deciding,
so the Changes tab's Submit and the palette's prompts cannot drift apart.

**Three dynamic families, each owning an id prefix that `CommandRegistry.sync` clears
wholesale**: `goto.`, `prompt.`, and `verify.check.`. A static command named under one
of those is silently deleted on that family's first emission, which is why none of them
is spelled `workstream.`, `project.` or `run.` — `workstream.rename`, `workstream.purge`
and `run.startRerun` are built-ins. The verification family is rebuilt **per selection**,
not per project, and off the main thread because it reads `verification.yaml`; a
generation counter drops a load that finished after the selection moved on. The list is
advisory — `Verification.Runner.start` loads the config again and is the only thing that
may refuse — and the receiver opens the Verification tab before starting, because a
check's output lives only in its own surface and the runner's refusals are states that
tab already draws.

**Commands that act on the selected workstream are received in `ContentView`**, not in
the sidebar: Reveal in Finder, Open on GitHub, Open Pull Request, Open in Shortcut, Copy
Branch Name, Copy Worktree Path. The sidebar's context menu reads row-local values
(`worktreePath`, `githubURL`, `branchName`) that nothing outside that row can see;
`ContentView.workstreamActionTarget` resolves the same facts from the selection, out of
`AppEnvironment`'s caches, and backs **both** the availability decision and the action,
so a row offering "Open Pull Request" and a receiver finding no URL cannot happen. The
three "open" rows are `.hidden` with nothing to open, the same choice the context menu
makes by omitting the item.

**A workstream's group is the colour of its tree-guide spine and a `Group` submenu, and nothing
else.** The spine segment each `workstreamRows` row draws is 2pt (`Layout.spineWidth`) and takes
the group's colour, or gray (`Workstream.Group.noneColor`) with no group — which is why gray is
not a group, and the `Group` submenu's None item carries a gray swatch. Blue is not a group
either: the selection fill is the accent, and a blue spine vanished on the selected row. This reverses an
earlier call: the coloured spine was mocked up and rejected in favour of a 7pt dot before the
headline, and the user chose it once the leading slot went to the agent-status dot. Assignment is a `Picker` inside the row's `.contextMenu`, labelled `Group`:
None with a gray swatch, a divider, then the six swatches, the current value checked. A `Picker` is what gives a
checked single choice in a context menu for free. `commitGroup` goes through
`Project.setGroup` and then `onProjectsChanged()` by hand, as `commitRename` does, because the
debounced save cannot see an id-preserving change. The colours are on `Workstream.Group` in
`WorkstreamGroupSwatch.swift`, not the model file, so the model stays free of SwiftUI. **The
submenu swatches are bitmaps (`swatchImage`, a non-template `NSImage`), not
`Image(systemName: "circle.fill").foregroundStyle(_:)`.** The `.contextMenu` is bridged to an
`NSMenu`, which renders a symbol image as a template and drops its tint: every swatch came out
white on first launch while the row's dot, drawn by SwiftUI, was coloured. One mapping,
`nsColor`, feeds both the bitmap and `color`, so the dot and the swatch cannot disagree.

**The sidebar is a `.plain` `List` on a tinted surface, and the selection is the rows' own
flat fill.** `SidebarStyle` (`Sources/Views/SidebarStyle.swift`) holds the three colours and the
reasons: the tint is the accent washed over the window colour, so it follows the user's accent
in both appearances; the fill is `selectedContentBackgroundColor` whether or not the list has
focus, because the sidebar almost never does — the terminal does — and the system's unfocused
grey read as a hover; and the `NSTableView` highlight is switched off by a representable in each
row's `listRowBackground`, because SwiftUI exposes no modifier for it and under either list
style AppKit paints its highlight *over* the row background. `.sidebar` was the capsule and the
vibrancy material; both went. **A selected row sets one `foregroundStyle` at its root** and
everything hierarchical inside (`.primary` through `.quaternary`) derives from it, so no label
checks `isSelected` for its colour. The consequence to keep in mind: a leaf that names a concrete
`Color` keeps it on the fill, and the status word, the roster word and `MeterBand`'s band 0 are
all blue — the default accent — so those three take `.primary` on the fill instead
(`ContextMeter.onSelectionFill`). Do not put a status-coloured word back on the selected row.

**Agent detail is drawn for the selected workstream only.** The status line, the context meter
and the subagent roster (`WorkstreamRow.showsAgentDetail`, and the `isSelected` gate around
`WorkstreamAgentRosterView` in `workstreamRows`) were on every row, and a sidebar of twenty
workstreams was twenty status lines and twenty bars to scan past to find a name.

**Every row ends with one status marker, in a fixed 12pt slot at the trailing edge**
(`WorkstreamRow.statusMarker`): a 7pt dot in the status colour while the agent has a live
session, a hollow ring when it is dormant, and the orange triangle when the worktree is gone. The
slot is always there, so every marker sits at one x and the column can be scanned. It is pinned
to the headline's first line rather than centred on the row, because the selected row grows a
status line and a meter underneath. The marker is always visible. **There is no hover remove
button; a workstream is removed from the row's context menu only.** An "x" used to replace the
marker in the same slot on hover, which hid the agent status exactly when the pointer was on the
row, and the user asked for it to go. Do not put a hover button back in that slot. The selected
row's status line has **no dot of its own** — one dot per row. It led the row briefly and moved
right at the user's request, leaving the leading edge to the group-coloured spine.

**There is no branch line under the headline.** It showed the branch, or the workstream's own
name when the headline was a PR title or task description, and it went because the user asked
for denser rows. The consequence to know: a workstream whose headline is a PR title or task now
shows its own name nowhere in the sidebar. The branch is still in the row's context menu ("Copy
branch name") and the Info tab. The PR status glyph that rode that line moved onto the headline
line, after the text.

**Two absences are decisions.** There is no menu-bar item: nothing in `AtelierApp.swift` knows
the selected workstream or its group (Rename Workstream just posts a notification), so "current
value checked, disabled with no selection" would need new plumbing, and the context menu is the
only assignment path. There is no sort or clustering by group, and the answer to "shouldn't
same-coloured rows sit together" is no: Tad, "I don't need same color together". Both sort
orders stay as they were. A hover swatch on the row and palette commands were mocked up too, and
Tad chose the context menu alone.

**`AppCommand.purgeWorkstream` and `.addNew` carry optional payloads**, and the absent
case is load-bearing in both. `purgeWorkstream(nil)` means "the selected workstream" —
a command closure is built once and never learns which one is active — and it still
lands on `confirmPurge`, so `purgeWarning` and `destroyableWorktreePath` stand where
they always did. A nil `.addNew` object means "the `atelier.bypassPermissions` default",
which is what ⌘N and every other producer wants; the palette's two variant rows post
`true` and `false`. Reading a missing payload as `false` would silently strip
permissions from ⌘N.

The two are on different transports, and the split is by *receiver*, not by importance.
**`AppCommand` is the typed channel for the commands `ContentView` receives** — the
twenty-two app-level ones, and the grouping is the source's own `// MARK`s: the seven
application cases, the seven navigation cases, archive and purge, and the six
selected-workstream actions above.
`AppCommandChannel.shared.send(_:)` replaces the post, `ContentView.handle(_:)` is the
single exhaustive switch that replaces twenty-one `.onReceive`s, and there is no `default:`,
so a case nothing handles does not compile. That is the property a `Notification.Name`
could never have: an unreceived post was a silent no-op, and an `.onReceive` installed in
a `@ViewBuilder` branch that happened to be unmounted was the same thing again,
intermittently. It is scoped to `ContentView` because `ContentView` is the always-mounted
root — the mount guarantee, not the transport, is what makes a single receiver safe.

**`.addNew` stays a notification because its receiver is `ProjectSidebar`**, along with
`.addProject`, `.renameWorkstream` and `.openDirectory`; the tab family
(`.toggleInfo`, `.focusAgent`, the toggles, `.switchByNumber`, `.openExternalBrowser`,
`.rerunScript` and the rest) stays because its receiver is `TerminalContainerView`. Each
of those is a second phase with its own always-mounted receiver, not an exception to this
one. Everything with more than one receiver or a genuinely broadcast meaning stays on
`NotificationCenter` permanently: the launcher seam
(`.workstreamCreated`/`.workstreamWorktreeReady`/`.workstreamCreationFailed`,
`.projectCreated`), `.agentBlockedOnPermission`/`.agentPermissionResolved`,
`.terminalActivity`, `.initializationStateChanged`, `.archivingDidStart`/`.archivingDidComplete`,
`.terminalSurfaceClosed`, `.worktreeGitActivity` and `Shortcut.Settings.tokenChanged`.

**`commandKeyAction` is one table across both transports**, deliberately. The ⌘-chords
the key monitor swallows are mixed — `⌘[`/`⌘]` are `AppCommand`s and `⌘{`/`⌘}`/`⌘W` are
still notifications — so it returns a `CommandKeyAction` naming which, rather than
forking into two lookup functions that can disagree about which chords exist.

**`QuickAction.unavailableReason` is the one copy of the quick actions' gate**, read by
the toolbar menu's `.disabled`, by the palette row that shows it, and by the receiver in
`TerminalContainerView` that runs the action. The palette deliberately does *not* mirror
the menu's repo-state filtering (offering Push only when something is unpushed): that is
the menu choosing a single primary action for one button, while a palette searched by
name should find "Commit" whether or not the tree is dirty.

## Keyboard Shortcuts
When adding, removing, or changing keyboard shortcuts:
1. Update `AtelierApp.swift` (menu commands)
2. Update `TerminalContainerView.swift` (workspace tab handling)
3. Update `HelpView.swift` (shortcut reference)
4. Update the shortcut table in `README.md`
5. Update the list below
6. Check the **two key monitors**, because half the real bindings are not in
   the menu at all: `AppDelegate`'s `NSEvent.addLocalMonitorForEvents`
   (Cmd+1-9, Cmd+L) and `ContentView.commandKeyAction` (Cmd+[/], Cmd+Shift+{/},
   Cmd+W). A chord one of those swallows never reaches a menu item, so adding it
   to the menu alone does nothing.
7. Both monitors run their body through **`WhisperKeyMonitor.reportingSwallowed`**,
   and so does the editor's ⌘P finder monitor; a new monitor that can return
   nil for a key-down must too. A monitor that swallows a key-down before the
   hold-to-speak monitor runs hides it, and the hold it should have cancelled
   as a chord — Right Command + 2 — went on to record silence and send
   Whisper's "Thank you." with a Return.
8. Both monitors ask **`KeyMonitorGate`** first, and a new monitor must too. The
   monitors are local, so they see key-downs in sheets, behind alerts and while
   the palette has focus; acting on all of them is how ⌘W in the New Workstream
   sheet closed the Execution tab behind it and stopped the dev stack. The gate
   passes the event through untouched unless it is in the main window with no
   sheet, no app-modal session, no palette (`CommandPaletteVisibility`, which
   `ContentView` mirrors because the palette is an overlay no window check
   sees) and no text field holding the keyboard. That last one is a behaviour
   change worth knowing: ⌘W, ⌘[/], ⌘{/}, ⌘1-9 and ⌘L do nothing while the
   sidebar rename or the browser address bar is being edited — including right
   after ⌘L put the caret there. Press Esc or click out first. Passing ⌘W through is safe only because `CommandGroup(replacing:
   .saveItem)` removes SwiftUI's File ▸ Close — put that item back and an
   unclaimed ⌘W closes the app's only window.

**App chords shadow the surfaces' own bindings, knowingly.** A local monitor runs
before any view, and a menu key equivalent runs before `keyDown` on a view that
does not override `performKeyEquivalent` — `TerminalView` does not. So with the
keyboard in a surface:
- Ghostty never sees **Cmd+Up/Down** (its default `jump_to_prompt`); the menu's
  Cycle projects takes them.
- Monaco never sees **Cmd+[ / Cmd+]** (outdent/indent) or **Cmd+L** (expand line
  selection); the monitors take them for workstream cycling and the address bar.
- **Cmd+1-9** switch tabs from inside both.
The alternative — let the focused surface keep a chord and act only when focus is
elsewhere — makes the app chords stop working exactly where the keyboard spends
nearly all its time (the agent's terminal), which is worse than the loss. It has
not been changed; if it is, `KeyMonitorGate` is where a focused-surface input
would go, and the menu items would need moving to a monitor to be gated at all.

**`HelpView.swift` is the list to reconcile against.** It is the one a user can
read, and every other list here has drifted from it at least once — this section
and README's table were both missing Cmd+N, Cmd+Shift+N and Cmd+comma, and this
one was also missing Cmd+T. The exception is Cmd+Option+←/→, which the menu
binds and *no* list carried, HelpView's included.

Current shortcuts:

Global — available everywhere:
- **Cmd+comma**: Settings
- **Cmd+/**: Help
- **Cmd+N**: New workstream, or new project when none is selected. The absent
  payload means "the `atelier.bypassPermissions` default" — see `AppCommand`.
- **Cmd+Shift+N**: New project, always
- **Cmd+Shift+C**: Toggle sidebar
- **Cmd+Shift+P**: Command Palette

Workstream — when a workstream is active:
- **Cmd+I**: Info
- **Cmd+1-9**: Switch tab (all tabs in display order). Positional, so no
  number reaches a closed tab — and every singleton but Info and Agent starts
  closed. Open them from the tab bar's quick-add buttons or the command
  palette; nothing is bound to them by name. Do not spell that set out here:
  `WorkspaceTabKind` is where `isCloseable` is declared, and Info and Agent are
  the only two that are `false`. It read "Changes, Execution and Verification"
  until Whiteboard became the fourth.
- **Cmd+Shift+[/]**: Cycle tabs
- **Cmd+Option+Left/Right**: Cycle tabs, the menu's own binding for the same
  two commands. `AtelierApp.swift`'s "Previous Tab" / "Next Tab" items carry it
  because `ContentView.commandKeyAction` reads the bracket chords off a monitor
  and a menu item cannot be given a chord a monitor swallows.
- **Cmd+Return**: Focus Coding Agent
- **Cmd+T**: New terminal tab
- **Cmd+P**: Find File (Editor)
- **Cmd+S**: Save (Editor)
- **Cmd+Shift+S**: Save As (Editor)
- **Cmd+W**: Close tab
- **Cmd+Shift+R**: Rename workstream
- **Cmd+Shift+W**: Remove workstream
- **Cmd+L**: Address bar (browser)
- **Cmd+Shift+Return**: Start/Rerun

Navigation:
- **Cmd+[/]**: Cycle workstreams
- **Cmd+Up/Down**: Cycle projects
- **Cmd+0**: Back to project

External apps — open the current workstream's directory:
- **Cmd+Option+B**: External browser
- **Cmd+Option+T**: External terminal

Hold key — not a chord, and in no menu or monitor list above:
- **Hold Right Option** (default; Right Command or Right Control in Settings),
  0.2 s or more, in a focused terminal pane: dictate. A tap or a chord is an
  ordinary modifier, so Right Option still types é.

## Dictation

Settings ▸ Integrations ▸ Whisper. Atelier never downloads a model; enabling
needs a valid local WhisperKit model directory. Release with Send on release on
sends text plus Return to the pane; off, the Dictation Client stays editable
(Enter inserts without Return, Esc discards).

- **`WhisperKeyMonitor` swallows one event: an Esc that cancels a
  transcribing take.** Otherwise a tap or chord must reach the terminal
  untouched, so it only observes the modifier and starts or cancels dictation.
  A first take's client never has the keyboard, so without that one exception
  Esc during transcribing reached the pane, interrupted the agent, and the
  transcript arrived anyway. It is consumed only when `Whisper.EscapeGate`
  finds no palette, sheet, modal or editor finder up (`KeyMonitorGate`'s
  values plus `EditorFinderVisibility`); with one up, the Esc is that UI's and
  the take continues. Do not widen it.
- **Its targeting gate is `Whisper.TargetGate`, not `KeyMonitorGate`.**
  `KeyMonitorGate` refuses a text field holding the keyboard, and the Settings
  Try-it field is one, in the same main window. Reusing it would make Try it
  unreachable.
- **Agent-pane detection is `TerminalSurfaceCache.isAgentSurface`**, which is
  keyed by the workstream's own id. `TerminalView.workstreamID` holds the
  *surface* id, so comparing it to a workstream id never matches.
- **WhisperKit runs in the `AtelierWhisper.xpc` service**, so a crash there
  cannot take down the terminals; the app shows the error dot and the next hold
  reconnects.
- Indicator dot: flashing amber is preparing the model, red recording, pulsing
  red transcribing, orange warning an error (reason in the tooltip and Settings'
  "Last attempt").
