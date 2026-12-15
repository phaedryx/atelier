# Changelog

Atelier was forked from [Factory Floor](https://github.com/alltuner/factoryfloor)
at v0.1.79. Everything below that release is Factory Floor's history; those links
point at the upstream repository.

## [0.3.1](https://github.com/phaedryx/atelier/compare/v0.3.0...v0.3.1) (2026-12-14)

### Features

* **whisper:** hold-to-speak dictation into terminal panes. Hold Right Option
  (or Right Command or Right Control, chosen in Settings) for a moment and
  speak. The live transcript appears in a palette-style Dictation Client panel.
  When you let go, the text goes to the pane that had focus when you pressed the
  key. With **Send on release** on, it is typed and submitted. With it off, the
  panel stays open for editing, Enter inserts the text and Esc discards it. A
  tap or a chord is still an ordinary modifier, so Right Option+e still types é.
  Transcription runs locally with WhisperKit and never touches the network.
  Atelier does not download a model: to turn dictation on, open
  **Settings ▸ Integrations ▸ Whisper**, point it at a local WhisperKit model
  directory (tested with `openai_whisper-tiny` and
  `openai_whisper-large-v3-v20240930_turbo_632MB`), and enable it. The model
  check also validates the tokenizer, and a Try-it field and a Last attempt
  caption let you test it there. macOS asks for microphone access on first
  use. A Coding Agent stopped at a permission prompt is never sent anything;
  the text stays on screen with a warning. Esc while transcribing cancels the
  take, unless a palette, sheet, modal or editor finder is open, which keep
  their Esc. A hold with nothing said does nothing: each clip is first checked
  by macOS's built-in sound classifier, so silence is never sent to Whisper and
  large models no longer turn it into "Thank you.", caption tags like
  `[BLANK_AUDIO]` and `(keyboard clicking)` are removed, and a transcript of
  bare punctuation counts as nothing said. WhisperKit runs in its own XPC
  service, so a model crash cannot take the terminals down, and the next hold
  reconnects. Known limits: an Esc pressed in another text field while a take
  is transcribing cancels the take, and an Esc cancel does not stop a final
  transcription already running in the service, so the next one waits for it
  (#258).

### Build System

* **whisper:** WhisperKit (`argmax-oss-swift` 1.1.1) is a new Swift package
  dependency. Only the embedded `AtelierWhisper.xpc` target links it (#258).

## [0.3.0](https://github.com/phaedryx/atelier/compare/v0.2.7...v0.3.0) (2026-12-10)

### ⚠ BREAKING CHANGES

* **ipc:** a full inbox now refuses a new message instead of evicting the
  oldest. `send_message` fails with the reason and `broadcast` names the full
  inboxes, because eviction answered "Delivered" for a message that was then
  dropped. `receive_messages` returns at most 64KB per call and reports how many
  are still waiting (#247).
* **ghostty:** every `.shared/` build of the xcframework must be rebuilt for
  v1.4.0; see Build System below (#242).

### Features

* **sidebar:** agent detail — the status line, the context meter and the subagent
  roster — is drawn for the selected workstream only. Every row ends with a
  status dot in a fixed slot at its trailing edge (filled while the agent is live, a hollow ring when
  dormant, the warning triangle when the worktree is gone), so a working or
  waiting workstream still says so without a status line per row. The branch
  line under the headline is gone; the PR status glyph moved onto the headline
  line. The group dot is gone: a workstream's group is now the colour of its
  tree-guide spine, 2pt wide, gray for no group. Blue and gray are no longer
  groups and cyan is new, so there are six; a workstream an earlier build stored
  as blue or gray loads with no group. No row draws a separator line. The list is now `.plain` on a surface
  tinted with the accent, and the selection is a flat, edge-to-edge fill in the
  emphasised selection colour whether or not the sidebar has focus — the
  `.sidebar` capsule went grey whenever the terminal had focus, which is nearly
  always, and read as a hover. Labels on the selected row derive from one root
  foreground style; the three blue leaves that would vanish on an accent fill
  (the status word, the roster word, the context bar's healthy band) take the
  row's foreground there.
* **groups:** a workstream can carry one of six named colors as its group, and
  agents can see it. The sidebar stays flat: the group colours the row's
  tree-guide spine (see the sidebar entry above, which replaced the original 7pt
  dot), and a `Group` submenu sits in the row's context menu, with no sort or
  clustering, because the colour is enough to tell related rows apart and
  clustering was rejected as more movement than the problem needs.
  The word is "group" and the value a color since what an agent cares about is
  relatedness, not hue. It is not the group record #235 added and #239 reverted;
  there is no group object, name or coordinator, and two workstreams are related
  exactly when they carry the same color. `list_peers` reports every peer's group
  and the caller's own, and takes a `group` filter; `broadcast` takes the same
  argument; a workstream an agent creates inherits its creator's group. All of it
  is read live from the sidebar through a lock-guarded mirror fed by `didSet` on
  `ProjectList.items`, because `.onChange` cannot see a change that leaves every
  id in place and an `ATELIER_GROUP` variable would be stale after the first
  recolor. A stored name this build does not know decodes to no group rather than
  dropping the workstream.
* **slot:** every workstream gets `ATELIER_SLOT`, a dense per-project integer
  starting at 1, exported wherever the `ports.yaml` names are. It is allocated
  once and stored, not hashed like ports, and stays held while the worktree
  directory exists, so a removed workstream's still-running stack keeps it
  (#236).
* **workstream:** open a worktree or project directory in an installed external
  editor or terminal from the sidebar, overview, menu bar, palette and Info tab,
  with an "Open With" submenu that remembers the app picked (#237).
* **ipc:** `open_agent_tab` can start a Cursor CLI agent (`agent: "cursor"`,
  optional `model`), wired into `atelier-ipc` through a per-workstream plugin
  directory. A spawned agent of either kind gets its own peer name and is told
  which peer started it (#238).
* **agent:** Settings › Coding Agent can pass
  `--dangerously-load-development-channels` with a list of channels to the
  Coding Agent tab (#244).
* **sidebar:** workstream rows no longer show a remove button on hover — it
  took over the status marker's slot. Remove from the context menu (#250).
* **ui:** ⌘⇧W is called "Remove Workstream" everywhere; the menu, palette and
  Help said "Archive" (#253).

### Bug Fixes

* **process-compose:** decode a process's `namespace` as a string or an array.
  v1.124.0 changed it, every `/processes` response failed to decode, and every
  dispose phase ran to its deadline (#240).
* **ui:** the tab bar's trailing icons are larger and brighter; they read as
  disabled (#245).
* **security:** an agent can no longer give a workstream it creates more
  permissions than its own, and terminal clipboard reads go back through
  ghostty's `clipboard-read` policy. IPC: the helper re-registers after
  Atelier restarts, concurrent `start_execution` calls produce one run, list
  arguments split on commas only, and closing a tab releases its task claims
  (#247).
* **purge:** the "unpushed commits" warning no longer fires on every untouched
  workstream, purge deletes only a branch Atelier created, a workstream that
  fails to load is no longer erased on the next save, and tmux sessions are
  keyed by workstream id so a rename no longer strands the agent (#248).
* **whiteboard:** moving a connected arrow is refused, concurrent writes to one
  board are serialised, a crashed page reloads from disk, and pending edits are
  saved on quit (#249).
* **execution:** a failing `prepare` step stops `execute` (the template sets
  `exit_on_failure`, and the Execution tab warns where it is missing); the
  free-port check probes IPv6; a live run's port variables keep their values;
  cancelling reaches the whole process group (#251).
* **ui:** app shortcuts no longer act behind sheets, the palette or a text field
  being edited — ⌘W in the New Workstream sheet closed the tab behind it — and a
  terminal takes the keyboard only when attached, not on every redraw (#254).
* **hooks:** dead hook paths are repaired, settings files are written only when
  they change, a second agent in the worktree no longer drives the Coding
  Agent's row, an interrupted turn ends, and the listener refuses browser
  requests. A per-launch token is sent but not yet required (#255).

### Build System

* **ghostty:** the submodule is pinned to v1.4.0 (from v1.3.1), which wants Zig
  0.17 instead of 0.15.2; the three workflows and `docs/ghostty-xcframework-build.md`
  name 0.17.1. Three things in the embedder API moved and are followed: the
  library was renamed, and the two xcframework targets now disagree on its name
  (`native` writes `libghostty-internal.a`, `universal` writes
  `ghostty-internal.a`, which `-l` cannot find), so the app links the
  xcframework as an Xcode dependency that reads the slice and file from its
  `Info.plist`, and the bridging header moves to the app target alone because
  the xcframework's module map and `ghostty/include`'s collide; clipboard reads name the representations they want and complete with a
  `ghostty_clipboard_complete_s`, so the read callback serves `text/plain` only
  when asked for it, refuses the primary selection macOS does not have, and
  answers a mode 5522 listing without reading data; and
  clipboard content carries an explicit length and is no longer promised a NUL,
  so writes decode bytes rather than a C string. The `confirm_read_clipboard_cb`
  slot, `nil` until now, gets a callback that approves — Atelier's standing
  policy — because 1.4's Kitty clipboard protocol can ask for confirmation on a
  write, where no read exists to pre-confirm, and the Zig side holds that
  pointer as non-optional. The three workflows check artifacts through
  `scripts/verify-ghostty-artifacts.sh`, which names the library the
  xcframework declares; CI's old check tested only that directories existed and
  passed over a slice the linker then could not use. Every `.shared/` must be rebuilt: an artifact built from v1.3.1 has no
  `libghostty-internal.a` and the link fails.
* **tests:** concurrent runs in different worktrees no longer share caches,
  sockets or settings, and the suite ignores the developer's git config (#246).

### Documentation

* **readme:** brought up to date with `main` (#252).

## [0.2.7](https://github.com/phaedryx/atelier/compare/v0.2.6...v0.2.7) (2026-09-27)

### Features

* **whiteboard:** `whiteboard_add_layout`, a sixth write tool that is not a
  drawing tool. The other five hand an agent a pen; this one hands it an
  arrangement — small multiples, lanes, or a before/after pair — and computes
  the coordinates itself. In a four-run evaluation every run sprawled to
  2000–2900px against `MAX_RENDER_EDGE` (1600) and two produced colliding arrow
  labels; both are placement failures and neither is fixable by asking agents to
  be more careful. One tool with a `layout` discriminator rather than one tool
  per layout, because every entry in `advertisedOrder` costs schema tokens in
  every session whether or not it ever draws, and it emits `Write.Skeleton` and
  nothing else — so it travels through the `add` op the page already has and
  every invariant that op maintains holds here without being restated. It is
  collision-free by construction, pinned in two places on purpose: the planned
  rectangles never overlap at their grown height, and the harness pins that the
  grown height is what the page really produces. Arrows are never labelled and
  the field is refused rather than ignored, which deletes the collision class
  the evaluation found, and no layout emits a bare `text` element — one does not
  wrap and has no container to clamp it. `lanes` bands rather than wrapping,
  with the lane labels repeated and no arrow crossing a band boundary, so
  nothing asserts an adjacency that is not true.
* **whiteboard:** a box or note is sized to its label, and the answer carries
  the geometry. Both were 220x90 whatever they said, so a label longer than
  three or four words wrapped inside and spilled out the bottom, and a caller
  had no way to know how wide anything was — it had to hold a column pitch in
  its head and got it wrong in every run of a real evaluation. Auto-sizing alone
  would have been strictly worse, trading a known-bad constant for an unknown
  one, so this is both halves. Nothing here measures text by hand: the converter
  does, through Excalidraw's own `redrawTextBoundingBox`, because a rolled
  `measureText` would have to reproduce the font string, line height,
  `normalizeText`, tokenizer and padding, and every one it got wrong is a box
  whose size disagrees with the words drawn in it. Placement deliberately stayed
  in Swift — the rule for the whole write path is now stated as "the page
  measures and reports; Swift places", because the column floor is the one
  invariant that must not break and the harnesses are run by hand.
  `whiteboard_update` regrows a container it retexts, grow-only, which is
  Excalidraw's own semantics rather than a policy invented here, and the board's
  extent is `getCommonBounds` rather than a min/max that read the board short
  for arrows and rotated elements — the direction that drops an element on top
  of something already there.
* **whiteboard:** a supplied `width` or `height` on a box or note is honoured
  exactly, and auto-sizing applies only where neither was given. Ask for 200 and
  get 200, not 220: a supplied width is never grown to fit a label and never
  floored at the default, and the same holds for height in both directions. Per
  axis, so a width alone clamps the wrap and lets the height be measured around
  it — and the label is measured wrapped at the *supplied* width, or the height
  that comes back is the height of a box nobody drew. A layout that derives
  column arithmetic and a width budget from the widths it supplies cannot
  enforce either if those widths are elastic, so both are pinned as tests rather
  than left as a comment. Refused on `text`, `arrow` and `mermaid` rather than
  ignored, the rule the mermaid refusal already states. `Live` now carries every
  element's rectangle as validation input, since a caller placing something
  relative to an element already on the board needs that rectangle before it can
  decide anything, and the geometry a write returns describes only what that
  write just did — a whole call too late.

### Bug Fixes

* **whiteboard:** an arrow can finally name a box created beside it.
  `whiteboard_add` advertised in four places — the refusal string, the tool
  prose, the `IPCProtocol` case and the docs — that an arrow may name an element
  added earlier in the same call, and 0.2.6's changelog entry repeated it. No
  caller could do it: Swift minted every id itself and read none off the entry,
  so the id was unknowable until the call returned and an arrow naming it was
  refused, which refuses the whole call and draws nothing. Every hand-composed
  diagram failed on its first attempt. It survived because every arrow test
  injected its own minter, pinning a batch no agent can compose. An entry may
  now declare an optional `ref`, a name of the caller's own, and an arrow's
  `from`/`to` may name either a real board id or a `ref` declared earlier in the
  same batch; Swift still mints the real id. `ref` is parse-time only — not on
  the skeleton, not on the op, no spelling in the page or the digest — so there
  is still one id vocabulary and no mapping table for the two ends to drift
  apart on. A forward reference stays refused, and a `ref` that collides with a
  board id or with another `ref` is refused up front, before anything is drawn,
  because a rule silently picking an end draws the arrow to the wrong one and
  reads perfectly well in the digest afterwards.
* **whiteboard:** the digest silently stopped being a complete record past
  roughly 60 elements, and the fallback its overflow note offered — `board.png`
  — is capped at 1600px while real boards run past 2000, so the labels are not
  legible at that scale. Both halves of the read path degraded together, exactly
  as a board got large enough to be worth checking. The byte budget is 32,000,
  derived rather than picked: measured against assembled digests of boards this
  feature really produces, an entry costs a flat ~89 bytes, so the cap holds
  ~355 clean entries against the 60–120 a well-formed board carries. It is a
  *ceiling* and that is pinned rather than claimed — a 30-element board answers
  with under 4KB and is byte-identical to what the old 8,000 produced, so no
  ordinary `read_whiteboard` pays for the raise. Truncation is now a choice
  about value rather than a leftover of position: the serious bug was
  referential, since file-order truncation can list an arrow whose endpoint it
  dropped, printing an id that appears nowhere else. An arrow is admitted
  together with the endpoints it names, transitively — Excalidraw lets an arrow
  bind to another arrow, and stopping at one hop just moves the dangling id one
  element further out. Elements are admitted in tier order, freehand last,
  because a stroke is the one entry whose loss the overflow note answers for
  honestly; an uncaptioned image is deliberately not down there with it, since
  its id is the entry point for `whiteboard_update(caption:)`. The header
  carries the board's element count and extent whether or not the list below it
  is complete, and the overflow note names what it left out by kind.
* **whiteboard:** the mermaid refusal told an agent that "colour and connections
  belong in the definition itself". For a node that is true; for an edge it is
  false, and false in the worst direction — an agent that wanted a red arrow was
  sent by the refusal to write `linkStyle`, got a black arrow, and had no
  recourse inside mermaid at all. A silent success reached by following a
  refusal is the shape this subsystem is organized against. Measured against
  `@excalidraw/mermaid-to-excalidraw` 2.2.2: `classDef`, `style` and `class`
  survive in full on nodes, while `linkStyle` is dropped in every form tested,
  so every converted arrow is `#1e1e1e` unconditionally. The refusal now names
  that split and points at `whiteboard_update` on an id the call answers with,
  which is the one thing that does work for edge colour. The converter's
  behaviour is recorded as a measurement rather than pinned as a check — it is
  not an invariant this codebase keeps — but the refusal's wording is pinned, so
  a later rewrite cannot re-broaden the advice back to the claim that was wrong.
* **sidebar:** a workstream row was keyed by one id and tagged with another.
  Rows iterated a cached id list but resolved their content — and their
  selection tag — through a cached positional index pair, and those caches are
  one frame behind by construction, since they are refilled from `onChange`
  after the body that already observed the mutated projects. So after a purge
  the removed workstream's id was still in the order list, its stale index
  pointed at whichever workstream had shifted into that slot, and the sidebar
  emitted two rows carrying the same tag: `List(selection:)` highlighted both,
  and clicking a third row handed the selection straight back to the stale twin.
  The pair was global, so a stale project index could also render one project's
  workstreams inside another's group. The caches now supply order and nothing
  else, membership is reconciled against the live ids on every render, and rows
  resolve their workstream by id out of the project value their own group was
  built from — so key, content and tag are the same id by construction. The
  index type is deleted, so nothing can index positionally again. Two related
  traps go with it: an unknown project id returned a blank `Project` whose
  identity changed every evaluation and now emits no row, and terminal activity
  wrote `lastAccessedAt` through the same positional pair, stamping the wrong
  workstream's timestamp and reordering the sidebar around it.
* **sidebar:** dragging the sidebar divider could strand a workstream row at its
  pre-resize frame — a selected row's highlight capsule left floating at the old
  width, over rows in a different project's group, still taking content updates
  but no longer taking geometry. The `GeometryReader` wrapping the list had
  discarded its proxy since #101, which deleted its last real use; the container
  stayed. It is not free: it can only hand the closure a proxy once its own size
  has resolved, so children lay out downstream of the previous pass rather than
  in it, and `List` under `.listStyle(.sidebar)` is an `NSTableView` that caches
  row rects and invalidates them on a bounds change. Across that extra hop the
  bounds change and the SwiftUI row updates arrive in no guaranteed order. The
  comment left behind names the replacements for when something here genuinely
  needs the container's size, so the wrapper does not come back.

### Build System

* **ci:** one release run per ref. v0.2.6's tag push dispatched the release
  workflow twice — two runs two seconds apart, same workflow, same `push` event,
  same sha, attempt 1 each. Two dispatches of one ref creation, not a re-run,
  and no repository-side cause exists: one `git push`, a remote tag object
  byte-identical to the local one, a single push URL with no hooks, and no other
  workflow triggering on `v*`. Most of the job already tolerates a peer — the
  draft create is guarded, the upload clobbers, publishing is idempotent — but
  the unsigned-build note's stacking guard reads the body and then writes it,
  which is written for a serial re-run and defenceless against a concurrent one:
  two runs reaching it together both see no note and both prepend one. A
  `cancel-in-progress` concurrency group on the ref means whichever dispatch
  arrives last wins and exactly one run reaches the release steps. For v0.2.6
  the duplicate was cancelled by hand; this makes that self-resolving.

### Documentation

* **agents:** `AGENTS.md` was 3057 lines and every agent loaded all of it. It is
  split into seven conditionally-loaded files under `docs/agents/`, keyed by a
  path routing table, leaving 243 lines of rules that apply everywhere. The
  split itself was a pure move — sections byte-identical, none split internally,
  no line duplicated or orphaned — and then an adversarial auditor checked every
  falsifiable claim against source and found 27 stale ones. Twelve of sixteen
  `file:line` citations in the IPC doc were wrong and three pointed past the end
  of a file that had since been split; coordinates are stripped rather than
  re-pinned, because the refactor that broke them is the argument against
  pinning. The rest were counts and enumerations that had rotted —
  `AppCommand` said twenty cases and listed eighteen against twenty-one,
  `ATELIER_DEFAULT_BRANCH` named four callers of six and exempted two producers
  from the base-branch rule by silence, four files said three singletons after
  Whiteboard became the fourth — and each is replaced by the rule and the symbol
  that declares the set rather than by a corrected list. Two parsers the IPC doc
  described as delegating had been deleted outright, which a count-only check
  passes: the count of three was right, and the things it named no longer
  existed in the state it put them in.
* **readme:** the README was 495 lines, roughly 300 of which were a
  process-compose config reference sitting between "how do I build this" and
  "what are the shortcuts". That material is now `docs/configuration.md`; the
  README keeps a file table, the namespace table and a pointer, and gains an
  Install section and a list of what a workstream actually gives you — it
  mentioned none of Changes, Verification, the whiteboard, the per-workstream
  MCP server, agent messaging, the palette or the browser. Several claims were
  wrong rather than merely long: the build recipe skipped the ghostty
  xcframework, which is not in git and which nothing builds for you, so
  following it ended at `ld: library 'ghostty' not found`; `ports.yml` and
  `ports.yaml` named the same file; a config `path` field that does not exist
  was documented twenty lines above "auto-detected with no override".
  `CONTRIBUTING.md` is gone — three of its nine sections were wrong, including
  a website that does not exist and a slashed branch-naming convention that puts
  a worktree a directory deeper than its peers — and what was still true moved
  into the README.
* **whiteboard:** three rationales that this release's own changes falsified.
  The digest's extent and the page's no longer answer the same question, since
  the page moved to `getCommonBounds` while the digest stays a min/max and so
  reads short for arrows and rotated elements — the comment claiming they agree
  is corrected rather than the maths being matched, because matching would mean
  reimplementing `getCommonBounds` in Swift, which is exactly the hand-rolled
  geometry the write path is organized around never writing. The mermaid
  measurement now lives in one place instead of being restated beside the layout
  tool, which is the duplication this file repeatedly says not to do. And the
  harness's save-gate flake has five observations, not three, one of them after
  a rebase onto two merged PRs — so it is not a property of one branch, which is
  the part that stops the next person bisecting for it.

## [0.2.6](https://github.com/phaedryx/atelier/compare/v0.2.5...v0.2.6) (2026-09-23)

### Features

* **whiteboard:** a per-workstream **Whiteboard** tab — an embedded Excalidraw
  canvas the user draws on. A fourth closeable singleton beside Changes,
  Execution and Verification: it opens from the tab bar's quick-add button or
  an agent's `open_tab`, starts closed, closes and reorders like the others,
  and has no keyboard shortcut. The board persists to the cache directory and dies
  with the workstream, on both archive paths. Its `WKWebView` is owned by
  `TerminalSurfaceCache` and parked in an offscreen window, never by a view, so
  a board goes on saving and answering while the user is looking at another
  workstream — the rule `ProcessCompose.RunSession` already exists for. A
  toolbar button captures a screen region straight onto the board, named by the
  SHA-1 of its bytes, which is Excalidraw's own `fileId` convention.
* **whiteboard:** an agent can see the board. `read_whiteboard` answers with a
  capped PNG render and a structured text digest, both produced by the save
  path the tab already had — no second render site. The digest names each
  element, its kind, its position and its words, so an agent can re-read what it
  drew; strokes and images are not transcribed, and the closing line says so
  only when there is a picture to open. Every identifier column is held to a
  character class and a byte bound, so nothing on the board can forge a column
  or inject a line into the read path.
* **whiteboard:** an agent can draw on it. `whiteboard_add`,
  `whiteboard_update` and `whiteboard_delete` take a narrow vocabulary — box,
  note, text and arrow — which Swift validates and normalizes and the page
  expands through Excalidraw's own `convertToExcalidrawElements`. Swift mints
  the ids and Excalidraw keeps them, so the ids an agent gets back are the ones
  the digest reports and `whiteboard_update` takes: no mapping table and no
  second vocabulary. `add` takes a list so a whole diagram is one call, and an
  arrow may name a box created beside it. The invariants the two halves have to
  keep are the ones a picture and a digest can silently disagree about: an
  arrow binds to its endpoints and is moved to them, moving an element drags the
  arrows attached to it, deleting one unbinds the arrows that named it, and an
  arrow whose endpoint does not resolve is refused whole rather than drawn
  floating. The tab opens only once a write has landed, so a refusal does not
  leave a pane behind for a change that never happened, and opening it never
  takes the user's selection — pair it with `request_attention` for that.
* **whiteboard:** `whiteboard_add` takes a fifth kind, `mermaid`. An agent hands
  over a mermaid definition and the board draws it as real boxes, arrows and
  labels through the converter Excalidraw already ships. A mermaid entry stands
  alone in its call, because its height is not known until it is drawn and a
  column laid out after it would be a guess. A diagram type the converter cannot
  express lands as one SVG image whose caption is the definition, so the digest
  is not blind to it — and when the converter silently degrades a type it does
  support into a flat picture, the answer says so rather than promising editable
  boxes.
* **whiteboard:** image transcription. A `caption` on `whiteboard_update` writes
  into an image's `customData`, which the digest has rendered since the read
  path was written — the agent is the OCR, opening the `board.png` that
  `read_whiteboard` names and recording what it says. A caption is refused for
  anything that is not an image and `text` is refused on an image, and each
  refusal names the other's field: a transcription on a box would be a second,
  invisible text channel, and reaching for `text` to describe a screenshot used
  to answer "Updated i1." having changed nothing.
* **ipc:** seven execution tools, giving an agent the Execution tab's
  capabilities as the verification tools give it the Verification tab's:
  `list_processes`, `read_process_logs`, `start_process`, `stop_process`,
  `restart_process`, `start_execution` and `stop_execution`. Work that depends
  on a running stack previously waited for the user or guessed.
  `list_processes` answers four states rather than one silence — no config, not
  started, running without a control socket, running — because "nothing is
  running" misleads in three of them, and it carries
  `Resolution.startUnavailableReason` verbatim so an agent and the Execution tab
  say the same thing about the same file. Logs are bounded twice, by line count
  and by a byte budget trimmed oldest-first, and say when they cut. There are
  no completion notices: a dev server is meant to stay up, so agents poll, and
  `start_execution`'s answer says so.
* **ipc:** `create_shortcut_workstream`, the tool equivalent of the sidebar's
  Shortcut button, so a workstream an agent creates carries its story — an Info
  card, and "Open in Shortcut" in the palette. It takes the same bare-id, `sc-`
  and pasted-URL spellings the sheet does. The name-and-collision decision is
  now one shared function rather than a copy per surface, refusing in a fixed
  order — an invalid branch name, the story already having a workstream, the
  rendered name being taken — with the wording chosen per consumer, since user
  copy and an instruction to an agent are different artifacts.
* **ipc:** `get_initialization_state` and `get_shortcut_story`. The Info tab was
  the one pane with no IPC read at all, and of what it shows only two things are
  Atelier's alone — a branch is `git`, dirtiness is `git`, a pull request is
  `gh`. Setup state in particular has no other route: it lives only in
  `Initialization.Runner`'s memory, so an agent whose build failed because
  initialization never finished had no way to find that out. The Setup row's
  sentences moved onto `Initialization.State.detail`, so the tab and the tool
  read one string. `get_shortcut_story` fetches rather than reading the cache
  the Info tab fills, marks a story `isStale` when the fetch failed and the
  cached copy is what came back, and distinguishes the four ways to have no
  story — none linked, no token, a token the keychain would not release, and a
  fetch that failed.

### Bug Fixes

* **ipc:** every non-string tool argument a model sent was mangled. `tools/call`
  coerced with `String(describing:)`, which only numbers survive:
  `JSONSerialization` returns `__NSCFBoolean` for a JSON boolean and renders it
  `"1"`, so `bypass_permissions: true` was refused reporting a value the agent
  had not sent; an `NSArray` rendered with parentheses, so
  `start_verification(checks: ["rspec"])` reached the runner as
  `["(", "rspec", ")"]` and was refused for an undeclared check named `(`; and
  `NSNull` became the literal `"<null>"`. Each JSON type now gets the spelling
  this surface's own readers already parse, and null is dropped, because absent
  is what a null argument means. The coercion lives in a file the helper and the
  app's tests both compile, which is how the old copy survived untested.
* **ipc:** `list_peers` could prune a peer that was mid-registration. The prune
  kept only the ids the store's answer named, and that answer is read across an
  `await` on a reentrant actor — so a `register_peer` that landed inside the hop
  was deleted while its own reply, carrying its peer id, was already on the way
  out. Its helper believed itself registered while the app answered nil for the
  rest of the session: send, receive and broadcast all told it to register
  first, and verification and task notices addressed to it were dropped. It is
  reachable from the coordinator workflow the docs recommend, verbatim — polling
  `list_peers` for a spawned peer *is* a read running while that peer registers.
* **ipc:** a `get_peer_status` reply could rebind a connection to another
  agent's peer. The post-response claim was gated on the payload's shape, and
  that tool answers a peer too — somebody else's. In the window between a
  connection being forgotten and its peer being retired, that peer is ownerless
  and still readable, so a read in it claimed the peer and the
  one-connection-speaks-for-one-peer rule then retired the caller's **own** live
  peer and bound its socket to the stranger. Its next call was told to register
  first and its inbox was gone, for a read it had made about somebody else. Only
  a `register_peer` reply binds a peer now, which is what the comment beside it
  always claimed.
* **ipc:** the MCP helper died on `SIGPIPE` instead of reconnecting. Only a send
  timeout was set on its socket, so a write to a socket the app had already
  reset raised a signal nothing handles — the reconnect path was unreachable
  exactly when it was needed, whenever the app was killed uncleanly between two
  calls. `SO_NOSIGPIPE`, per socket rather than a process-wide ignore, so the
  failure arrives as the `EPIPE` the round trip already reads as a closed
  connection.
* **ipc:** `open_agent_tab` no longer freezes the window while it resolves git
  and `ports.yaml` for a tool call the user did not make. Both reads ran inside
  a main-actor hop, against their own doc comments, because the surface id they
  needed was minted there. The surface-independent work is hoisted and runs
  detached, so it blocks neither the main actor nor the IPC actor — the first
  fix took it off the main thread and onto `IPC.Service`'s own serial executor,
  which would have queued every other agent's tool call behind several git
  spawns.
* **ipc:** a long check name in a verification notice is cut on a grapheme
  boundary, not a byte one. The cut stripped trailing UTF-8 continuation bytes
  and left the orphaned lead byte in place, so it produced a replacement
  character and overshot the budget in exactly the case it was written to
  prevent, under a comment claiming the opposite.
* **execution:** pressing Stop at the wrong moment killed Atelier outright, with
  no log. `ProcessCompose.Client` writes to a raw control socket with no
  `SO_NOSIGPIPE` and nothing ignoring `SIGPIPE`, and the process table polls
  that socket once a second for the life of every run — so the window between a
  connection succeeding on the listen backlog and the write landing is ordinary
  rather than exotic. Setting the option alone would have relocated the symptom,
  turning a rare crash into "Could not reach the process manager" at the
  ordinary end of every run, so a peer that has closed now maps to the same
  not-running state the table already treats as expected before Start and after
  Stop.
* **execution:** a `down` that did not confirm no longer orphans its server
  unreachably. The socket was unlinked whether or not `down` succeeded, and the
  socket is the only handle anything has on a phase server — so a `down` that
  hit its deadline, precisely when the server is most likely still alive, left
  it beyond every route. Leaving the file is what lets the next run of that
  phase rebind over it and ask the orphan to leave.
* **editor:** typing in a file and pressing ⌘⏎ no longer discards the edits.
  `fileLoaded` was view `@State` under a container keyed on the workstream, so
  leaving the tab destroyed it, a fresh view read the flag as "never loaded",
  and the file was reloaded from disk over the user's unsaved work — taking the
  dirty dot and the ⌘W save prompt with it. The flag lives on the model
  `TerminalSurfaceCache` owns now, and re-entering a tab attaches its existing
  buffer rather than reloading, which also keeps the undo stack, cursor and
  scroll position across a switch.
* **editor:** one Monaco model could alias two files and save over the wrong
  one. A tab navigating from `foo.swift` to `bar.swift` overwrote the model it
  already held, so that model's Uri went on saying `foo.swift` while it carried
  bar's text — and the next tab to open `foo.swift` adopted it, displayed bar's
  contents, and saving from it wrote bar's text over foo. There was no duplicate
  Uri anywhere in the table, which is why it went unnoticed: the divergence was
  content against Uri. A Uri mismatch is a navigation now — the tab releases its
  old model and resolves the new path's own.
* **editor:** adopting a buffer another tab had open and dirty no longer marks
  those edits clean. The adopting tab re-stamped the model's clean baseline, so
  an agent calling `open_editor` on a file the user was editing silently made
  the dirty dot and the ⌘W prompt disappear over real unsaved work. An adopted
  buffer is no longer stamped or overwritten, and the adopting tab is told the
  dirty state it inherited.
* **editor:** a debug row under the ⌘P file finder, rendering the query and the
  first matching path, is gone from release builds along with three
  keystroke-frequency `print` calls. `EditorView` also had a byte-for-byte copy
  of the shared language table; deleting it gives the Changes diff the
  `.dockerfile` extension that only the copy carried, so `foo.dockerfile` no
  longer highlights in one surface and renders as plaintext in the other.
* **git:** `git status --porcelain` was parsed without `-z` in two places, so no
  non-ASCII filename has ever shown a modified or untracked badge in the file
  tree — git C-quotes the path, `café.txt` arrives as `"caf\303\251.txt"`, and
  the tree looks a badge up by what the directory listing returned. The changes
  popover rendered the quoted spelling. Both go through one parser now, which
  also consumes the second record git spends on a rename (and reverses, so the
  destination comes first): left in the stream it parses as an entry whose first
  two characters look like a status, and everything after it is one record out
  of step.
* **git:** the repository's default branch is what git says it is. A
  `development` branch was probed ahead of `origin/HEAD`, so a repository whose
  real default is `main` but which merely *carries* a long-lived `development`
  answered `development` to every caller — and the answer is cached per
  directory, so one wrong resolution was wrong everywhere for the session: the
  base new worktrees are cut from, the Changes tab's diff base, the ahead count,
  the exported `ATELIER_DEFAULT_BRANCH`, and prune's clean decision, which is
  the one with teeth — a branch merged to `development` but not to `main` read
  as clean and was *offered for deletion*. `origin/HEAD` now wins wherever git
  has set it; the `development` preference is kept immediately below it rather
  than deleted, for a repository whose default really is that.
* **git:** a relative clone remote is refused where it is typed. `./foo` and
  `../foo` were passed through, but `git clone --bare` runs with the
  just-created empty container as its working directory, so the path resolved
  against a directory the user never named — what they saw was a clone that
  built a container, failed, removed it, and reported a git error naming a path
  that appeared nowhere in what they typed.
* **git:** `~` abbreviation no longer produces a path pointing nowhere. A bare
  prefix test with no separator rendered `/Users/<name>-old/repo` as
  `~-old/repo`.
* **github:** a draft pull request renders as a draft. The project overview
  switched on the raw state string, so a draft drew green two sections below the
  same pane drawing it grey, and a closed-unmerged PR took the open symbol. The
  sidebar was worse in a different way: it drew a glyph only for a merged PR, so
  draft, open and closed were all identical tertiary text and an open PR could
  not be told from a closed one. Both rows now carry the status value rather
  than the string, with colour and symbol from the one shared style — which
  makes an open PR louder in the sidebar than it was, and is what makes draft
  distinguishable from open.
* **archive:** purging a workstream ran three cleanup steps fewer than removing
  one. Releasing permission holds and dropping the mcp-config and `--settings`
  files were written into `remove` alone, so a purge left an agent stopped on a
  permission banner waiting out a deadline nothing would service, and leaked
  both files into Caches for good. Both paths now run one shared tail, so a step
  added to it cannot go missing from the other — and `remove` gained the
  initialization-state clear it never had, which had been growing by one entry
  per archive for the life of the process.
* **archive:** deleting a project tore down its workstreams. Its three paths —
  the sidebar's Delete, the sweep that drops a project whose directory has gone,
  and Clear Projects — each evicted surfaces and cleared agent state and nothing
  else, so a running verification check's terminal *and its process* survived
  the session (nothing but the verification runner can reach that surface), an
  offscreen webview and its window leaked per workstream, tmux sessions kept
  running, and every per-workstream file stayed in Caches. All three go through
  the archiver now, which also serializes the tmux kills rather than firing one
  blocking child per workstream at the cooperative thread pool.
* **archive:** archiving from ⌘⇧W, the menu or the palette no longer drops the
  user on the onboarding screen beside a full sidebar. That path never moved the
  selection off the workstream it had just removed; it now moves to a sibling,
  or to the project when nothing is left. The sidebar's own removal already did
  this, which is how the two copies came to differ.
* **archive:** pressing Purge no longer freezes the window before the
  confirmation alert can draw. The warning probe ran `git status` and a
  `@{upstream}..HEAD` log inline on the main actor, through a runner that blocks
  its thread for the child's whole life. It runs off the main actor now, on a
  dispatch queue rather than the cooperative pool, and publishes the warning
  before the target so the alert cannot come up offering a plain "Purge" over
  "nothing would be lost" for a worktree the probe is about to report dirty.
* **terminal:** working in a terminal tab counts as activity. `.terminalActivity`
  was posted with the *surface* id, and only the Coding Agent tab's surface id
  is also a workstream id — while both receivers key by workstream id. So an
  hour's work in a terminal tab moved no row in Recent order and refreshed no
  commit/push quick-action state. The owner is resolved at post time, by asking
  the three things that hold a surface, so the fix covers surfaces no view
  creates; neither receiver changed.
* **terminal:** opening a new browser tab no longer kills and relaunches a live
  dev stack. The guard asked the port detector rather than the run, and the
  detector reports nothing whenever the `atelier-run` helper is missing — which
  is the state the Execution tab already warns about — so with the helper gone,
  every New Browser stopped the stack and started it again.
* **agents:** a subagent whose start event was dropped no longer appears as a
  second main agent. The roster's upsert defaulted to main, and hook delivery
  fails silently by construction — `atelier-hook` posts with a one-second
  timeout and exits 0 when the port file is missing — so a lost `SubagentStart`
  made a subagent a main run for its whole life: sorted first in the sidebar as
  a second "Claude", and painted stalled by the sweep, which is exactly the
  delegation case the sweep is written to leave alone. It is derived from the
  agent id now.
* **hooks:** a hook listener that reaches a terminal state rebuilds itself.
  `setupListener` guards on the listener being nil to stay idempotent and
  neither terminal state cleared it, so a failed listener made every later
  start a no-op and hook delivery was over for the session — the probe correctly
  reporting "No Signal" with nothing able to repair it, since the app starts the
  listener exactly once. The rebuild is bounded at five attempts backing off to
  16s and reset on every ready, is identity-guarded against a start that has
  already installed a replacement, releases the port file before clearing the
  port, and separates a deliberate stop from a listener ending on its own, so a
  retry scheduled just before a quit cannot take the rendezvous from an instance
  that is still running.
* **ports:** the embedded browser retargets when a dev server restarts on a
  different port. The `atelier-run` launcher cancelled its scanner once a port
  was selected and dropped to a 60-second cadence after sixty polls, so a Vite
  server falling to the next free port left the browser on the dead one and the
  "Starting dev server…" overlay up for up to a minute. What that bought was
  write volume rather than scan cost, so the snapshot is now compared before it
  is written and the scan runs for the life of the run: two reads a second and
  no I/O in steady state.
* **ports:** a `ports.yaml` declaration cannot shadow `ATELIER_SURFACE_ID`,
  `TMUX` or `TMUX_PANE`. Those three are assigned per surface *after* the merge,
  so a declaration was silently inert in every terminal, while the unattended
  phases return the merged set unchanged and passed the declared value verbatim
  to every verification check, every initialization step and `dispose`. One line
  meaning two different things depending on which surface reads it is worse than
  either outcome alone. `PATH`, `HOME`, `SHELL`, `TMPDIR`, `USER` and `LOGNAME`
  are deliberately still accepted — they fail loudly in the user's own terminal.
* **verification:** a workstream's leftover pid and status files are swept when
  the runner forgets it, which is the one place that can do it — they had
  accumulated in Caches for the life of every install.
* **localization:** three components took their copy as `String`, which binds
  the overloads that do not localize, so roughly fifty user-facing strings never
  reached the strings table however carefully they were maintained there — every
  directory action button's tooltip and VoiceOver label, eleven settings toggles
  and their descriptions, and the entire keyboard shortcut table. All 558
  existing entries were parsed for key-value drift before the flip, so no
  visible text changed; twelve genuinely missing keys were added. Separately,
  the onboarding screen decided `gh` authentication by comparing a *localized
  display string*, so any rewording would have turned the dot green and hidden
  the "Run: gh auth login" hint for a `gh` that is not authenticated; it
  resolves through the same shared function the settings row already used.
* **localization:** the sidebar's workstream count is a real plural. It was a
  bare format key, which yields "1 workstreams"; this adds the project's first
  `Localizable.stringsdict`.

### Performance

* **whiteboard:** panning and zooming a board no longer re-saves and re-exports
  it. Excalidraw fires its change callback for view state as well as elements —
  every pan, zoom step, selection and hover — and each one armed a full scene
  serialise, a PNG export that re-fetches and base64-encodes every asset, and a
  digest re-parse. Scheduling now compares what a save would actually write;
  the agent write path stays ungated, because it has just changed the scene.
* **verification:** the Verification tab's Run button no longer makes up to six
  sequential git calls on the main actor, and keys the answer by the project
  rather than by the worktree, so the cache misses once per repository instead
  of once per worktree.

### Refactoring

* **workspace:** one git surface, in the toolbar. The PR status badge moves out
  of the tab bar's trailing cluster to sit beside the GitHub action menu, so the
  state of a branch and the next thing to do about it are read in one place. It
  goes in as a sibling of the GitHub repo button rather than inside it, because
  that lookup is keyed by the project's checkout and gating anything on it hides
  it outright for every container-layout project. With the badge two points
  away, "Open #3306" comes out of the action menu — an open PR over a clean tree
  now shows the badge alone, and Close PR is reached from the command palette,
  which carries every quick action regardless of repo state.
* **ipc:** `IPCService.swift` is split into one file per tool group, matching the
  four tool surfaces the enum already names. It was 2132 lines; the actor, its
  state, its exhaustive dispatch and its lifecycle stay behind at 482. None of
  it compiles into the MCP helper, so the split costs that binary nothing.
* **settings:** tool detection moved to `Sources/Models/ToolStatus.swift`. It
  spawns child processes and is read by the environment, onboarding, the
  workspace and the IPC layer; it sat in `SettingsView.swift` only because
  Settings was the first surface to render it.

### Build System

* **setup:** `scripts/setup.sh` is the single copy of worktree setup, with one
  subcommand per phase (`ghostty`, `editor`, `hooks`, `build`). The orphaned
  worktree-create hook three documents credited with doing this had not run for
  anyone, which is why a new worktree arrived with an empty `ghostty/`, no
  build-artifact symlinks and no Monaco bundle. `docs/worktree-setup.md` carries
  the `initialization.yaml` that has to be placed by hand to wire it up, since
  that file lives outside every worktree by design.
* **setup:** the ghostty step no longer prints a green tick over artifacts that
  are not there. `ln -sfn` succeeds over a missing target and the tick was
  unconditional; it probes the result and exits non-zero with an actionable
  message.
* **ci:** `dev.sh` always delegates to `build-editor.sh` rather than calling it
  only when the bundle is missing. `build-editor.sh`'s own staleness check is
  the only thing that looks at `editor/src/`, so anyone editing the editor and
  running the suite was testing the previous bundle — it passed and told them
  nothing, which is worse than failing, and the whiteboard tests drive a real
  host that loads it.
* **ci:** `test-ghostty.yml` can pass. It named a value ghostty's option does
  not accept, a scheme the project has never defined, and skipped xcodegen and
  the Monaco bundle — none of it noticed because the workflow is dispatch-only.
  It now tracks `ci.yml`, deliberately without that workflow's Ghostty cache,
  whose key is the submodule commit this job has just moved. A shell injection
  in the tag input is closed along with it.
* **ci:** the unsigned-build note on a release body no longer stacks when a
  partially failed workflow is re-run.
* **test:** the suite stops leaking process-compose servers and stops killing
  other worktrees' test processes. Eight orphaned phase servers were found live
  with the oldest three weeks old; the phase tests now sweep them, age-filtered
  so a concurrent test host's live server is not taken down mid-test. Separately,
  the process-runner test's sentinel was a shared constant matching any
  concurrent suite's child, and its cleanup asserted a count immediately after
  `pkill` returned, which is not the signalled processes having been reaped —
  the first made every parallel worktree sabotage the others, the second was a
  race inside a single run. The sentinel is per-test-instance now and both
  checks poll with a bound.

### Documentation

* **agent-roster:** six claims the code no longer supports are corrected, and
  one stale strings key the app can never look up is removed. The calibration
  that shaped the audit is that this codebase deliberately keeps unused things
  and writes down why, so the job was to separate deliberate retention from
  stale assertion.
* **shortcuts:** the keyboard shortcut lists in `CLAUDE.md` and `README.md` are
  reconciled with the bindings that actually exist, and the update procedure
  gains the step it was missing: half the real bindings live in one of two key
  monitors rather than in the menu, so following the old five-file list for a
  monitor chord produced a menu item that does nothing.

## [0.2.5](https://github.com/phaedryx/atelier/compare/v0.2.4...v0.2.5) (2026-09-18)

### Features

* **ipc:** a claimable, project-scoped task queue — `add_task`,
  `get_pending_tasks`, `list_tasks`, `claim_task`, `complete_task` and
  `fail_task`. Add several units of work once and let any peer in the project
  pull the next one, instead of a coordinator dispatching each by hand with
  `create_workstream`. Claiming is exclusive and keyed by `ATELIER_SURFACE_ID`
  rather than peer id, so an IPC reconnect — which mints a new peer id for the
  same surface — cannot make an agent look like a different actor attempting
  its own earlier claim. Tearing down a workstream reverts every task claimed
  there to pending, so a dead peer's work does not stay claimed forever.
* **ipc:** `close_tab`, the counterpart to `open_tab` and `open_agent_tab`. A
  controller that spawns a peer into a tab for a bounded task — a reviewer, a
  test-writer — can now tear that pane down once the job is done rather than
  leaving it for the user to close by hand. Closes a singleton pane by kind or
  a terminal by `surface_id`; closing Execution also stops the running dev
  stack, exactly as the user's own close of that tab does. Info and Agent stay
  permanent. Closing an already-closed tab, or a `surface_id` nothing owns, is
  success rather than an error, which is what makes it safe to replay.
* **ipc:** `get_session_checkpoint` and `update_session_checkpoint`. A durable
  free-text note per workstream, independent of the transcript, for an agent to
  record where it left off — for itself, or for whoever picks the workstream up
  next. One checkpoint per workstream and no history: it is shared with any
  other agent working there, and each save replaces the last.
* **ipc:** `PeerInfo.lastUserPromptSecondsAgo`, on `get_peer_status` and
  `list_peers`, so a coordinating agent can tell whether a peer has had direct
  human input rather than inferring it from the peer's actions. A coordinator
  once watched a peer merge a PR, concluded it had gone off brief, and
  broadcast that — when the user had told the peer to do exactly that in its
  own terminal. Atelier's own synthetic keystrokes are excluded: the
  unread-messages nudge marks its prompt before typing it, so an autonomous
  notice cannot read as a human walking up to that terminal.
* **editor:** "Paste to Agent" on the code editor's context menu. Right-click a
  selection and it is typed into the Coding Agent's terminal without being
  submitted, so the user can add context before sending. Quiet no-op when the
  Coding Agent tab was never opened, the same fallback every other
  terminal-injection path takes.
* **editor:** the file tree walks with the arrow keys. It was a `ScrollView` of
  `Button`s with no selection for the keys to move, while its own sibling,
  Changes' file tree, documented keyboard navigation as the reason it kept
  `List`. It is a `List(selection:)` over `DisclosureGroup` now, which also
  brings native indentation and the disclosure gutter. One trade: a long
  filename truncates with a middle ellipsis instead of scrolling sideways — a
  `List` nested in a horizontal `ScrollView` loses its own vertical scrolling
  and virtualization, which is the same trade the Changes tree already made.
* **execution:** the process table is a real `Table` — named, resizable,
  sortable columns. It was five fixed-width cells with no header row at all, so
  nothing on screen said what the 24-point column was, and a process with no
  readiness probe rendered an empty cell indistinguishable from a column that
  was not there. Sorting is on the status *string* rather than on `isRunning`,
  because the string is what the row shows and grouping equal strings is what
  scanning for what is not up actually wants.

### Bug Fixes

* **ipc:** a purged or archived workstream releases its task claims. The claim
  recorded the workstream id as the agent's own environment spells it —
  `ATELIER_WORKSTREAM_ID`, exported lowercased — while the archive paths
  released by `UUID.uuidString`, which Foundation spells uppercase, and the two
  were compared with a case-sensitive `==`. Nothing ever matched, so every task
  claimed in a workstream stayed claimed for the rest of the session once that
  workstream was gone: the exact incident the queue was built to fix. The
  comparison is case-insensitive, and lives in the store rather than at the
  caller so it is not case-sensitive for the next one.
* **ipc:** `close_tab` no longer tells an agent that Execution cannot be closed.
  The tool description, the advertised kinds and the helper's own server
  instructions all still said Execution was refused and that the tool could not
  stop a dev server — stale since the run lifecycle moved onto
  `ProcessCompose.RunSession`, which is what made closing it possible with no
  view mounted. The code, and a test, had accepted it for a release. An agent
  closing that pane believing the call was inert would take down the user's dev
  stack, so the prose now names the side effect rather than denying it.
* **execution:** the first Start after a relaunch no longer reattaches to a
  stale tmux run. `beginRun` killed only the session it had *recorded*, and
  nothing records one when the tmux restore returns early — which it does
  whenever the view cannot resolve a command, an empty execute selection or an
  unresolvable binary. `tmux new-session -A` then attached to the previous
  launch's server, still running the old selection, while the run was marked
  started and the selection the user had just made never ran. Start now also
  kills the session it is about to start in.
* **execution:** a workstream removed mid-reclaim no longer starts a run into
  its own deleted worktree. Start awaits `process-compose down` when something
  still holds the execute socket, and that wait retained the run session through
  its own task, past the archive that dropped it from the surface cache — so the
  run began afterwards and put a dev-server surface, cwd set to a worktree being
  deleted, somewhere nothing was left to evict it from. The reclaim is
  cancellable now and the archive cancels it.
* **environment:** a detached HEAD no longer blanks the branch app-wide. Both
  single-worktree refreshes assigned the probe's answer unconditionally, and
  `git rev-parse --abbrev-ref HEAD` answers nothing for a detached HEAD — so
  opening the Info tab mid-rebase, or any git activity at all reaching the HEAD
  watcher, cleared the sidebar's branch label, the PR badge and Copy Branch
  Name until the next successful probe. Nil now keeps the last known branch,
  which is the rule the fifteen-second sweep already stated and enforced.
* **environment:** the Info tab refreshes GitHub info for a worktree on a
  detached HEAD. The call was gated on a resolved branch, though it takes an
  optional one and writes the repository and open-PR caches regardless — only
  the per-branch PR lookup needs a branch at all.
* **environment:** one dirtiness answer per worktree, not two. The
  fifteen-second sweep ran `git status --porcelain --ignore-submodules=dirty`
  twice for every worktree — once for the Info tab's cleanliness, once for the
  quick-action menu's `hasUncommittedChanges` — and the two could disagree. The
  second spawn is gone and the value is derived from the first; the throttled
  single-path refresh now writes both fields from its own one probe for the
  same reason.

### Documentation

* **claude.md:** the IPC tool table lists the two checkpoint tools, and the
  localization rule states its one carve-out — labels registered with Monaco's
  own APIs inside the editor bundle, which has no access to `NSLocalizedString`.
* **editor:** the file tree's cursor comment describes the clear that exists
  rather than a rejected alternative, and names the coupling it depends on
  (`navigateToFile` writing `currentFilePath` synchronously). The tree's icon
  credit says Material Icon Theme, which is what it has rendered since the
  vendored vscicons fork was dropped.

## [0.2.4](https://github.com/phaedryx/atelier/compare/v0.2.3...v0.2.4) (2026-09-16)

### Bug Fixes

* **editor:** an agent-opened editor loads the file tree. `open_editor` calls
  `addEditor` directly and cannot reach the view-local refresh that fills it,
  so a file an agent opened got a tab and a git-decoration-free, permanently
  empty tree beside it. The watcher's lifetime is now derived from
  `model.hasEditorTabs` instead of started by whichever caller happened to add
  the first tab, deliberately not gated on the view being active — `open_editor`
  paired with `request_attention` opens a file in a workstream the user is not
  looking at yet, which is the case this fixes.
* **quick-actions:** a shell that will not launch no longer kills the app.
  `runShellCommand` read `terminationStatus` outside the do/catch around
  `process.run()`, so a `$SHELL` naming a binary that is gone — an uninstalled
  fish, a Homebrew shell moved by an upgrade — raised an uncatchable
  Objective-C exception instead of landing in the already-written failure
  path. Commit, Push, Create PR and Close PR all spawn through here.
* **changes:** a renamed file's +/− counts are the edit, not the whole file.
  `git diff --numstat` without `-z` prints a rename as one combined field,
  `old => new`, which never matched the map keyed on the last tab-separated
  field; the file fell through to the untracked fallback and was reported as
  added in full, a count that also feeds the large-file guard. `--numstat`,
  `--name-status` and `ls-files --others` all take `-z` now, which as a side
  effect stops non-ASCII paths from being quoted into keys that can't match
  either.
* **security:** file names can no longer become AppleScript code. Opening a
  file in Terminal with nvim built its script by interpolating a Swift value
  into an AppleScript literal into a shell command, escaping only the shell
  layer — a file named `z" & (do shell script "touch atelier-pwned") & "`
  closed the AppleScript literal and the rest compiled. Both layers now leave
  Swift entirely: values travel as `NSAppleEventDescriptor` parameters into a
  constant script, and the shell layer is closed by AppleScript's own `quoted
  form of`. The same conversion covers Settings' CLI install, which runs as
  root.
* **verification:** a check whose wrapper never writes a pid is no longer
  stuck forever. A missing pid file correctly means "still starting," but
  nothing bounded how long that could go on being true — a surface that failed
  to spawn its child left the row on Running for the rest of the session, with
  Stop and its SIGKILL grace both no-oping on a group that never existed.
  `completionPass` now retires such a check after a 30s `startupGrace`,
  recording it exactly as a check whose process disappeared.
* **initialization:** cancel waits on the run it cancelled, not on the slot.
  The cancellation poll waited for `running[workstreamID]` to go nil, which a
  new run claiming the freed slot — a manual Rerun, a late worktree-ready
  racing a purge — kept it from ever seeing, burning the full 30s before a
  purge proceeded believing setup was still live in the tree it was about to
  remove. The poll now compares run identity instead of slot occupancy.
* **ipc:** retiring a peer no longer wipes a surface its successor occupies. A
  helper's documented reconnect re-registers under a new peer id carrying the
  same surface before the old socket's close lands, and the unconditional
  clear on release reached past the live agent that had already taken the pane
  over — silencing nudges there for the rest of the session with no event left
  to restore them. Release now skips the clear while another context still
  names that surface.
* **hooks:** removal only strips atelier's own commands from an entry. Install
  and uninstall both dropped a whole hooks-array entry once any command inside
  it was recognized as Atelier's, taking a user's own appended command down
  with it. Both paths now filter the inner array and drop the entry only when
  that empties it.
* **git:** `hasUnpushedCommits` fails closed instead of reporting false, the
  same fix already made for `hasUncommittedChanges`: a probe that cannot run
  at all — git missing, the deadline hit — now returns nil rather than
  claiming nothing is unpushed, and `purgeWarning`/`orphanPurgeWarning`, the
  only warnings shown before an irreversible `git worktree remove --force`,
  surface "possibly unpushed commits" instead of silently dropping it.
* **settings:** the `gh` auth dot follows the `ghAuthenticated` flag, not the
  detail string. `ToolRow` compared the display text to the literal "Not
  authenticated," contradicting its own contract that the string is free to be
  reworded — localizing it, as the project's own rules require, would have
  silently flipped the dot green for a `gh` that isn't authenticated.
* **ipc:** `roundTrip`'s receive timeout now bounds total elapsed time rather
  than being rearmed on every chunk, so a reply trickling in over many small
  reads could no longer stretch a tool call's 15s deadline to several times
  that and block every other MCP call behind it — the helper is a
  single-threaded read loop.
* **launcher:** `PortScanner.active` is confined to one queue instead of being
  read on a timer and written from the caller's thread under an
  unsynchronized race masked only by the timer's initial delay. Also drops a
  `.stopped` snapshot write that raced the same file's deletion for no
  observable effect — deletion alone is the signal every consumer already
  relies on.
* **git:** `fetchDefaultBranch` strips only a leading `origin/` prefix, not
  every occurrence. A branch legally named `feature/origin/thing` was mangled
  by a `replacingOccurrences` that deletes every match, into a name that
  doesn't exist on the remote, so the fetch silently did nothing. Pulled into
  the `stripOriginPrefix` helper the file's two other call sites already used
  correctly.

## [0.2.3](https://github.com/phaedryx/atelier/compare/v0.2.2...v0.2.3) (2026-09-15)

### ⚠ BREAKING CHANGES

* **process-compose is a requirement, not an integration.** Two UserDefaults
  keys are removed with their settings UI. `atelier.processCompose.enabled`
  defaulted off, so "off" was a supported state in which a worktree got no
  setup at all, nothing ran, and five surfaces each explained the silence a
  different way — an existing user who never found the switch goes from
  "nothing runs" to everything running. `atelier.processCompose.binaryPath`
  named a binary explicitly and was the escape hatch for the installs the
  search misses — `go install`, nix, mise and asdf shims all sit on PATH but
  outside the three searched directories — and those are now simply not found;
  the fix is a symlink into `~/.local/bin`. process-compose appears instead in
  Settings → Environment under Detected Tools, between `git` and `tmux`, and on
  the onboarding screen as a required prerequisite with an install link. Both
  rows are fed by `ProcessCompose.Settings.resolveBinary()` rather than the
  generic binary search, so a green row above a Start button reporting "not
  found" is unreachable.

* **One `execution.process-compose.yaml`, in the project directory, and no
  approval gate.** The lookup was four tiers — `atelier.process-compose.y*ml`
  then `process-compose.y*ml`, each in the worktree and then the project
  directory — and a reader had to hold that precedence in their head to predict
  what would run. It now reads one name in one place, and nothing inside a work
  tree is read at all. A project still carrying any of the old names goes
  inert, and the refusal is the migration story: `RunCommandPlan.unavailableReason`
  and the Execution tab both name `execution.process-compose.yaml` and the
  project directory, so such a project is told what to create and where. The
  `execution.` prefix exists because a repository may run process-compose for
  its own reasons, and such a file declares the project's namespaces rather
  than Atelier's. **The approval machinery goes with the tiers it gated** —
  `ScriptTrust`, `ConfigApprovalView` and the `atelier.approvedConfigFiles` key
  are gone, and `PhasePolicy.plan` drops from four preconditions to two. A
  config could once arrive with a clone; it cannot now, because
  `Project.directory` sits outside every work tree, so the file was placed by
  hand. That is the same rule `verification.yaml` already stated, and it now
  serves three config files with no exemption. The regression that comes with
  it, stated rather than buried: an ordinary (non-bare) clone's committed
  `process-compose.yaml` used to arrive in each worktree and was gated before
  `dispose` ran it, and is no longer read. Sniffing whether the file is
  git-tracked was rejected for the reason it was rejected for verification — it
  makes the gate depend on a fact the user cannot see. There is still no
  override file.

* **The `bootstrap` namespace is gone; worktree setup is `initialization.yaml`.**
  Setup is an ordered list of commands, which is not what a process supervisor
  is for: the namespace had to carry `depends_on` graphs to express "then", it
  cost four preconditions before anything could run, a control socket and a
  `--keep-project` poll to discover whether the processes had succeeded — and
  `up -n bootstrap` against a namespace nobody declares does not fail, it idles
  forever with no output. A file whose whole schema is name, command and shell
  says the same thing without any of it. `ProcessCompose.Phase.bootstrap`,
  `AsyncSetupService`, `AsyncSetupState` and `PhasePolicy.state(for:)` are
  removed. A project that still declares a `bootstrap` namespace is told so on
  the Info tab's Setup row rather than quietly stopping getting setup, since
  the namespace is simply never named on a command line again.

* **The `verify` namespace is gone; checks are `verification.yaml`.** Almost
  every hard part of verification existed to work around running it through a
  process supervisor. Checks are N independent one-shot commands whose output
  you want to watch, so each now runs as a single command in its own Ghostty
  surface — and with them go the control server, `liveClients`, `sealedRunIDs`,
  the `restart: exit_on_failure` trap that sealed watched failures as `.notRun`,
  and the empty-namespace idle gate. **A check's output lives in that surface
  and nowhere else.** It is never captured, never persisted, does not survive
  quitting, is destroyed when the check is re-run, and no output crosses the IPC
  boundary at all — which retires `outputTruncated`, the 200-line tail and the
  one-shot log window with it. `atelier.verifyRun.<workstreamID>` and
  `atelier.verifySelection.<workstreamID>` are dropped, with `Verification.Store`
  and the checklist they served; one key survives, `atelier.verifyChecks.<workstreamID>`,
  holding each check's latest verdict, duration, stamp and run id. There is no
  Run all and no top-bar Stop: every row carries its own button, gated on
  whether *that check* is running.

* **Five process-compose namespaces become three** — `prepare`, `execute`,
  `dispose`. The two that left are the two above, and both left the supervisor
  rather than the app.

### Features

* **verification:** a project declares its checks in a `verification.yaml` in
  the project directory, and each one runs as `<shell> -lic '<command>'` in its
  own terminal, with the worktree as cwd and every `ports.yaml` name in scope.
  The row is one line — glyph, name, run button, stale marker, duration — and
  the triangle is the only toggle, which is a deliberate reversal of the shape
  this replaced, where the whole row was an invisible button and there was no
  triangle at all. The run button follows the *name* rather than the trailing
  edge, so it is unmistakably that check's button; the ragged column it forms is
  the cost, and the trailing edge belongs to what a user scans down. Expanding
  shows that check's terminal, read-only and scrolling inside itself, so colour,
  progress bars and cursor addressing all render — it is a real terminal rather
  than a pipe. Checks are independent: any number run at once, each stops on its
  own, and a stopped check offers Run rather than Re-run, because a stop is the
  user deciding this check should not have run. Three things measured rather
  than reasoned about, each of which fails *silently* when it is wrong — the
  process **group** id is read with `ps -o pgid=` and never `$$` (measured: a
  backgrounded `sh -c` reported `$$` as 56980 against a real pgid of 56974, and
  under `$$` `stop` signals nothing and `isAlive` reads the same ESRCH as
  "gone"); a check with no pid file yet is *starting*, never finished; and the
  exit code comes from a file, because ghostty's own source says its macOS exit
  detection does not work.
* **worktree:** a project declares what a new worktree needs in an
  `initialization.yaml`, and the steps run once, in the background, the moment
  the worktree exists. Sequential, file order, halt on the first failure — the
  one deliberate difference from verification's checks, because setup steps
  normally depend on each other and running the rest after a failure works
  against a half-built worktree and buries the error that mattered. Each step is
  `<shell> -lc` through `ProcessRunner.capture`; `-lc` and not the `-lic` a
  check gets, because a step has no tty and an interactive shell without one
  writes job-control warnings to the stream a failure's message is read from.
  There is no UI and that is the design rather than an omission: setup is
  something that happens to a worktree, not a pane anyone works in, so the Info
  tab's Setup row names the running step and its position, carries the tail of a
  failed one, and offers Rerun.
* **project:** a newly created project starts with one commented template per
  config file the app reads — `verification.yaml`, `initialization.yaml`,
  `ports.yaml` and `execution.process-compose.yaml`. Scope is the two paths that
  *create* the directory, and deliberately not the picker or the drag-and-drop,
  which adopt a directory the user already had: writing there would leave
  untracked files in a repository they merely registered. Each writer lives on
  its config type beside that type's `fileNames`, so one place knows each
  filename, and each refuses when *either* spelling is already present — seeding
  a `ports.yaml` beside an existing `ports.yml` would win the lookup and hide the
  project's real declarations. Whether a template's example is commented out is a
  per-file safety decision rather than style: verification's check and
  process-compose's process are live (an all-comments file would replace the
  actionable empty state with a dead end, and a process-compose config that
  fails to decode makes Start idle forever), while initialization's step and
  ports' entry are commented, because one would *execute* behind every new
  worktree and the other would claim a real port.
* **ipc:** `list_verification_checks` and `open_tab`. The first is the only way
  an agent can learn a check's name at all — `verification.yaml` lives outside
  every work tree and "Restrict to worktree" is on by default, so before this a
  name could only be found by guessing one and reading the refusal. It carries
  `Load.unavailableReason` verbatim, so a missing file, an unparseable one and
  one declaring nothing stay three answers rather than collapsing into "declares
  no checks", and an agent and its human are told the same sentence about the
  same file. `open_tab` opens Changes, Execution or Verification, keyed by the
  same `WorkspaceTabKind.id` `list_tabs` reports so there is one vocabulary
  rather than two; it goes through `ensureSingleton` and never
  `activateSingleton`, and the answer says so, because an agent that reads
  "opened" as "they are looking at it" waits for a reaction nobody had.
* **ipc:** a verification result is posted **per check**, as that check
  finishes, rather than as one summary when the suite ends — and for every run,
  including the ones the user pressed Run for, which used to finish silently. A
  run an agent started is addressed to the surface that asked, because two
  agents in one worktree report the same workstream name; a run nobody asked for
  goes to the Coding Agent surface. One run-level notice survives, for a run
  that completed nothing and was not stopped, because "0 of 0 failed" is both
  true and a green suite.
* **palette:** a refused command says why, and eleven more commands reach the
  palette. `PaletteCommand.availability` answers with three cases rather than
  two — `.available`, `.hidden` and `.disabled(reason)` — because the stored
  prompts were hidden whenever the agent could not take the text, which is the
  common case, so the palette simply came up shorter with nothing to say why.
  Worse, nothing decays `surfaceStates`: a `Stop` hook that is lost or never
  sent hid every stored prompt for the rest of the session. Disabled rows now
  sort below every runnable one whatever they score, and running one refuses
  *without dismissing*, so the reason stays on screen. New: Purge Workstream,
  New Workstream in both permission modes, Commit/Push/Create PR/Close PR under
  a Git category reading `QuickAction.unavailableReason`, the six
  selection-scoped actions the sidebar's context menu already had, and one
  `Run Check: <name>` per check the project declares, rebuilt per selection.
* **execution:** the process checklist can select nothing, and Start is what
  goes quiet. The last checked box used to be disabled, explained only by a
  tooltip on a disabled control, because the store had two states for three
  meanings — `PhaseRunner` reads an empty name list as *start everything*, so an
  empty selection came back from UserDefaults as "all", re-ticked every box and
  ran the whole namespace. `ProcessSelection` gives it the third state, and
  `namesToRun` is where the distinction stops being losable: `[]` for `.all` and
  **nil** for `.nothing`, so a caller cannot flatten them into the one value a
  runner reads as everything.

### Bug Fixes

* **hooks:** the port file is deleted only when it still names the quitting
  instance. `~/Library/Caches/atelier/hook-port` is one rendezvous shared by
  every Atelier on the machine, and `stop()` unlinked it on quit whatever it
  held — so quitting a worktree's debug build deleted the *running* release
  app's port, and because `atelier-hook` exits 0 without posting when the file
  is missing, that silenced hook delivery for every Claude Code session on the
  machine. The surviving app reported "No Signal" and was right, with nothing
  able to say why. One release app plus one `./scripts/dev.sh br` reached it.
  The comparison is exact on the trimmed contents; a prefix match would read
  `607980` as `60798`.
* **agent:** a false No Signal verdict recovers during a long silent tool call.
  Once a silent tool outlived `longWorkGrace` the run flipped `.stalled`, and
  the sweep's guard then stopped it ever asking `HookChannelProbe` again — so a
  `.down` verdict was frozen until the tool returned, in exactly the scenario
  where real traffic is by definition absent. The probe also now accepts a ping
  reply that lands after its check concluded `.down`: such a nonce is evidence
  that *postdates* the failure, the opposite of the stale mid-check case the
  discard was written for.
* **verification:** a stop's kill grace no longer kills the next run. `stop`
  schedules a SIGKILL five seconds out, and the task guarded on "is *a* run of
  this check going" — so a stop at t=0 and a re-run at t=2 had the stale task
  fire into the new run at t=5. Capturing the `Spawn` is no defence: its file
  stem carries no run id, so both runs share one pid file and the stale task
  reads the new group out of it. The damage was silent and misattributed — the
  new check has `stopRequested` false and a killed wrapper writes no status, so
  the row recorded `.failed(-1)`, a check apparently crashing, with nothing
  tying it to a Stop press two runs ago.
* **verification:** a check already running refuses by name, and the rest still
  start. The guard threw on the first clash while its own doc comment said
  otherwise, which bit hardest on the IPC path: `start_verification` with no
  `checks` means all of them, so one running check refused an agent's entire
  run. The refused names come back on the run, the whole call is refused only
  when there is nothing left to start, and the refusal names *every* clash
  rather than the first, so a caller does not retry into the second.
* **verification:** re-running a check attaches its new terminal instead of the
  dead one. The surface id is derived from the workstream and the check's name,
  so it is identical across a re-run and SwiftUI was never told the surface had
  been replaced — the open group kept the destroyed terminal on screen, frozen
  on the previous run's output, while the new check ran unseen.
* **verification:** the stale marker can clear on a workstream whose last
  session quit mid-run. Per-check records are written as each check finishes
  while the run was stored only at seal, so a quit in between left records with
  no run, which the staleness gate read as "nothing to compare" — every row on
  that workstream wore the stale marker permanently, across relaunches, with no
  edit able to clear it. A check covered by the live run no longer renders
  "running" and "stale" at once either.
* **verification:** the staleness watcher is released rather than only disarmed.
  Disarming clears the FSEvents callback but cannot clear `onChange`, which
  captures the view, so a watcher still held in `@State` retained a copy of the
  view per Verification-tab mount.
* **workstream:** a purge stops verification through its runner. The archiver
  reached past the runner to shut the socket down directly, and that call
  returns immediately when the socket does not exist yet — so a purge landing in
  the window before the run bound reported it dealt with and went on to `dispose`
  and `git worktree remove --force` with a suite still coming up in that tree.
  The wait is bounded, and `forget` runs before the destructive work so a check
  outliving an expired wait finishes into nothing rather than announcing a
  result for a worktree being deleted.
* **ipc:** `open_editor` stores a worktree-relative path, matching the unit every
  other producer of that list uses. The absolute path was stored, the worktree
  was prepended a second time, and the tab opened onto "no such file" even
  though the tool call had just verified the file existed.
* **tabs:** the tab strip's scroll arrows are drawn as indicators rather than
  buttons. They were `Button`s with an empty action, so each chevron took press
  feedback and a hit target and did nothing when clicked; they also leave the
  keyboard and accessibility order, where they were focusable controls that did
  nothing.
* **execution:** Stop and Rerun read as buttons. They were borderless and
  transparent until hovered, at 10/11pt, so the two controls that matter while a
  stack is up were the least visible things in the pane and Start was the only
  one that looked pressable.
* **process-compose:** a run whose namespace shut itself down is no longer
  reported as a timeout. `PhaseExecutor.run` returned as soon as the poll
  concluded without waiting for the capture, so a nil output reached the outcome
  merely because the store had not happened yet — and the run was persisted with
  a diagnosis of an event that never occurred, which is its only explanation.

### Performance

* **hooks:** a request's headers are scanned once, and what it may buffer is
  bounded. The scan copied the whole accumulated buffer and restarted from byte
  0 on every chunk, so a request delivered in N chunks cost N scans and N copies
  of a growing buffer; it now resumes from three bytes behind the last position,
  three being the most of `\r\n\r\n` that can lie behind a chunk boundary, and
  subscripts `Data` directly. Nothing bounded the buffer at all — a client could
  accumulate without limit and a `Content-Length` was waited on however large it
  claimed to be. The 4 MiB ceiling is argued from the cost of being *under* it:
  refusing a real `PostToolUse` drops the event and leaves a tool bracket open,
  which the stall sweep reads as a wedged agent.

### Refactoring

* **process-compose:** the config cluster resolves off the main actor, as one
  value. The locate, the YAML parse and the binary lookup all ran synchronously
  on the main actor on every tab switch. `ProcessCompose.ResolutionModel` owns
  that work now, and the eight `@State`s three refresh functions wrote become
  one `Resolution` published in one assignment — so *agreement*, the invariant
  those functions existed to hold, is held by construction rather than by
  convention, and a consumer reading mid-refresh sees the previous pass whole
  rather than a half-updated one.
* **workstream:** the archiver clears a workstream's agent state itself, instead
  of four call sites remembering to. It is cleanup belonging to archiving, and a
  third archive path would have forgotten it — a forgotten `clear` fails
  silently, leaving stale states and rosters and a permission edge never posted.
* **git:** the dead unmerged-commit log is deleted. Nothing had read it since
  `WorktreeDetailSheet` went in 2e6f2f8. The point of the change is the docs
  rather than the deletion: that log was one of three sites named in the
  `BaseBranchSetting` all-or-none rule, which allowed exactly two ways out —
  delete it, or move all three — and a deletion that left the docs saying three
  would be the failure that rule exists to prevent. All six places asserting the
  claim move together, and the rule now says deletion is the only sanctioned way
  to reduce the count.

### Documentation

* **security:** `SECURITY.md` describes the location rule, not the approval gate
  that went with it. It promised a `ScriptTrust` approval sheet, fingerprints
  over the loaded YAML, and re-asking when their contents change — none of which
  exists — named five process-compose namespaces when there are three, and said
  a verification run's output is captured rather than shown in a terminal, which
  is now exactly backwards. Worst of it was the closing line, "a path that runs
  any of them without approval is a vulnerability; please report it", which
  invited reports against the shipped design. The replacement states the
  argument the code actually makes, which is the stronger one, and names an
  invariant that can actually be violated: a path by which Atelier reads or
  executes one of these files from inside a work tree.
* **verification:** the citations, counts and retention claims in `AGENTS.md`
  that drifted across the verify rewrite are corrected against the current
  files, including a reversed claim about what a live read keeps on screen and
  the precondition counts left stale by removing the process-compose switch.
  Five doc comments absorbed into the wrong functions are reunited with the ones
  they describe.

## [0.2.2](https://github.com/phaedryx/atelier/compare/v0.2.1...v0.2.2) (2026-09-12)

### ⚠ BREAKING CHANGES

* **`process-compose.override.yml` is no longer loaded or approved.** The config
  lookup is now four tiers, the first of which exists — `atelier.process-compose.y*ml`
  in the worktree, the same name in the project directory, then
  `process-compose.y*ml` in each — and exactly one file is loaded. Tier one is
  what the override stood in for: a worktree that wants its own arrangement
  names its own config and says so, rather than having two files merged by rules
  a reader has to hold in their head to predict what runs. A worktree still
  carrying an override file will silently stop contributing it, and the fix is
  to fold it into an `atelier.process-compose.yaml`.

  The `atelier.` prefix exists because a repository may run process-compose for
  its own reasons, and such a file declares the project's own namespaces rather
  than Atelier's five. It was indistinguishable from an Atelier config and won
  the lookup outright, so `bootstrap` and `prepare` silently did nothing,
  Verification reported no checks, and Start ran `up -n execute` against a
  namespace nobody had declared. Precedence follows explicitness, not location.
  Tier three still beats tier four, so a project with a single unprefixed config
  is unaffected.

### Features

* **verify:** a fifth process-compose namespace, `verify`, and a Verification
  workspace tab that runs it against the worktree and reports each check as the
  poll sees it. Checks are chosen from a checklist whose selection persists per
  workstream, the latest run is persisted with its stamp, and a failed check
  carries the tail of its own output. That tail is the only copy that survives
  the run — the log lives in the control server, which is torn down once the run
  is sealed — so every string the truncation flag drives says as much, and points
  at re-running the one check rather than at a fuller log that is nowhere.
* **ipc:** `start_verification` and `check_verification`. A start answers with a
  run id rather than a result, because a real suite outlives an MCP tool call;
  the result reaches the agent two ways, as a summary posted into its inbox when
  the run ends and as a read it can perform itself, since delivery is a pull and
  the nudge is best-effort. The completion notice is the first message Atelier
  sends on its own behalf, which is why `IPC.Message.from` became a `Sender`
  enum — a run finishing has no peer behind it, and a reserved peer would have
  had to be filtered out of `list_peers`, out of a broadcast audience, and out
  of the surface map.
* **ipc:** an agent can act on the workstream it is running in — `list_tabs`,
  `read_review_comments`, `open_editor`, `request_attention`, and
  `open_agent_tab`, which spawns a terminal tab already running a second agent
  rather than pasting into a shell. There is no approval gate and that is a
  decision rather than an omission: every one of these acts on the caller's own
  workstream and no other, and `atelier.agentIPC` already defaults off.
* **ipc:** `create_workstream` makes a new workstream, with its own worktree and
  its own branch, and with a prompt starts an agent in its Coding Agent tab —
  the surface whose id *is* the workstream id, so the user opening that
  workstream lands on the conversation. It inherits `bootstrap`'s approval gate
  by not touching it: the handler posts the same three notifications the UI
  producers post, and `ContentView`'s handler is what runs `PhasePolicy`. It
  deliberately does not take the selection.
* **sidebar:** create a workstream from a branch that already exists on origin,
  from a GitHub button on each project row. This needed its own path rather than
  the existing one: `createWorktree` runs `worktree add -b <name> <dir> <base>`,
  so a branch that lives only as `origin/<name>` *succeeds* and produces a
  worktree named for that branch while holding the base branch's code. The
  dialog resolves the branch before anything is created, so a typo or a branch
  another worktree already holds is a message in the sheet rather than an
  optimistic row that appears and rolls back.
* **palette:** jump to any project or workstream by name. The palette had
  exactly one navigation command — Back to Project — in an app whose whole shape
  is many projects times many workstreams. Also adds the menu actions that were
  reachable by chord but not by search: New Workstream, New Project, tab and
  workstream and project cycling, Focus Address Bar, Toggle Sidebar, and a deep
  link per Settings pane.
* **context:** the context meter's numbers come from Claude Code's status line
  rather than from the transcript. Hook payloads carry no token or context
  fields at all; the status line command is the one interface Claude Code hands
  the figures to, already resolved, including whether the session is on a 1M
  window — a fact nothing else can observe from outside the process. Atelier
  never writes the user's `statusLine` key, which holds a single command;
  instead the agent launches with a `--settings` layer naming `atelier-statusline`,
  which POSTs the payload and then runs the user's own status line verbatim. A
  session with no configured status line falls back to the transcript, because
  registering one anyway would give a user a status line they never asked for.
* **sidebar:** the context meter is on the same color scale as the plan usage
  bars below it. Four bars in one sidebar ran two palettes, so a color meant one
  thing in the top three and something else in the fourth. The two pressures are
  now split across two channels rather than folded into one: capacity colors the
  bar, and the absolute token count colors the number. The old single color made
  the bar lie about the one thing a bar is read for — 250k of a 1M window is a
  quarter full, and the quality floor painted that stripe orange.
* **tabs:** quick-add buttons for Changes, Execution and Verification, and a
  workstream now opens with Info and Agent and nothing else. The singletons are
  opened when they are wanted, from those buttons, the command palette, or their
  toggles. The seed and the `activeTab` clamp move together, because a saved
  `.changes` restored onto a strip with no Changes tab renders the pane with
  nothing selected.
* **changes:** the "Files changed" tree is styled like the editor's — plain list
  style over the window's own background instead of sidebar vibrancy, so the two
  trees in one window stop reading as two different surfaces — and carries the
  vscicons file and folder icons at the editor's metrics. The A/M/D/R status
  letter moved to the trailing slot in a fixed-width frame, so the letters line
  up down the tree.
* **editor:** Palenight for dark appearance, vendored as a real VS Code theme
  extension. Monaco here is `@codingame/monaco-vscode-api` with the theme and
  textmate service overrides, so a theme's `tokenColors` actually apply — on
  stock Monaco, where Monarch does the tokenizing, most of them would be inert.
* **editor:** vscicons artwork for the file-tree icons, including the
  compound-extension walk that picks the right icon for names like
  `foo.test.tsx`.
* **sidebar:** projects are `DisclosureGroup`s with a tree-guide spine down
  their children, instead of project and workstream rows as flat siblings
  separated by 8pt of indent and nothing else. The group owns the triangle but
  not the state, so the expanded set still persists where it did; the project
  header is the group's *label* rather than a Section header, because a section
  header is not selectable in `List(selection:)` and that row has to keep its
  tag. A project row can also be double-clicked to rename, which the overview
  pane could already do and the sidebar could not.
* **sidebar:** one workstream order, everywhere. A Recent/A-Z picker already
  existed on the project overview, but the sidebar and the Cmd+[ / Cmd+] cycle
  both hardcoded recency — so flipping it changed one list of three. All four
  surfaces now read `atelier.workstreamSortOrder` through a single comparator,
  and the picker moves to Settings → General, since it governs the whole app
  rather than one pane. Sorting is on the label, so a renamed workstream sits
  where the sidebar says it does.

### Bug Fixes

* **process:** concurrent git captures no longer starve each other. `ProcessRunner.capture`
  blocked the thread it was called on while its drain needed a thread of its own
  to deliver EOF; when the callers are Swift `Task`s that pool is the cooperative
  one, `hw.ncpu` wide rather than libdispatch's ~64, so the waiters consumed the
  very threads that would have completed them. Measured in 0.2.1 with twelve
  workstreams: 14 of 14 cooperative threads parked in `capture`, every child
  killed at its deadline, `tmux -V` blowing a 120s bound. The user-visible
  symptom was a workstream stuck on "Preparing Coding Agent..." and git
  operations that had already succeeded on disk being reported as failures.
  `ProcessRunner.PipePump` now moves stdin, stdout and stderr together in one
  `poll(2)` loop on the calling thread, so starvation is unreachable by
  construction rather than by having enough threads. The suite's own wall clock
  fell from 205s to 115s, which is the same contention measured a different way.
* **process:** the deadline kills the process group, not just the child. A child
  that backgrounds something and exits leaves the grandchild running past the
  deadline, holding the pipe, and Foundation has reaped the child by then — so
  `terminate()` has nothing to signal. `sh -c 'server &'` is an ordinary thing
  for a project's own command to be, and one repro left 36 stray `sleep`
  processes behind in a single run. Both facts this rests on were measured
  rather than recalled, because being wrong means signalling a stranger: a pid
  live as a group id is never reissued (~98,000 forks drove the counter a full
  lap past an orphaned group and the number was never allocated), and anything
  calling `setsid` — the tmux server — escapes, which it must.
* **process:** `ProcessRunner.kill` no longer waits without a deadline. SIGKILL
  is not refusable but it is not instant either, and a child in an
  uninterruptible kernel wait — a dead NFS mount — parks the caller's thread on
  it forever. It is now bounded by the same grace period; giving up costs a
  zombie until the process finally dies, which beats never returning.
* **workstream:** a half-created workstream no longer reaches the durable store,
  and the ones already stranded are repaired at launch. A workstream whose `git
  worktree add` has not finished has no `worktreePath` — a wanted *in-memory*
  state, so the sidebar row can appear immediately — but `ProjectStore.save`
  re-encodes the whole list, so any unrelated edit during the creation window
  cemented the half-made record. A quit in that window left a workstream that
  could never render: the detail pane spun on "Preparing workstream..." forever
  and nothing in the UI repaired it. `save` now drops nil-path workstreams, and
  `reconcileStrandedWorkstreams` reattaches records whose worktrees are still on
  disk, matching on **branch** rather than name so a name freed by a purge and
  reused cannot reattach a record to the wrong worktree.
* **workstream:** only one path-validity sweep runs at a time. The 15-second
  timer called `refreshPathValidity` unconditionally and each sweep spawns a
  fresh detached task, so a sweep that outlived its own period stacked — and
  every one of them fans a blocking capture out per worktree. The guard is a
  timestamp with a ceiling rather than a flag, because a flag cleared in a
  completion block that never runs disables the sweep for the rest of the
  session, which is worse than the stacking and silent. A request arriving
  mid-sweep is deferred, not dropped.
* **sidebar:** a dead hook channel is reported instead of inferred. The 45-second
  silence mark used to set the yellow "stalled" dot directly, which was wrong far
  more often than right — a build, a long response and a slow MCP call all pass
  45 seconds routinely. It now asks `HookChannelProbe` whether events are
  arriving at all, by writing a real payload to the real hook script and waiting
  for the nonce to come back out of the listener; only prolonged silence past a
  much longer threshold, with no tool in flight and no compaction and no
  permission prompt, reports a wedge. A verified-down channel masks exactly the
  two states that absence established, and a banner in the sidebar's bottom bar
  covers the case no row can speak for — a channel already broken at launch
  leaves every row silent.
* **shell:** backticks in agent system prompts are no longer substituted by bash.
  Ghostty does not hand a surface command to `/bin/sh -c` on macOS; it runs it
  through `bash -c`, and the outermost token was fish-quoted with double quotes,
  inside which bash performs command substitution. So a new workstream opened
  with a wall of `bash: register_peer: command not found`, the IPC prompt arrived
  with every backticked tool name deleted from it, and the auto-rename prompt was
  worse — bash *ran* its `git branch -m` and the `mkdir`/`echo` pair, on every
  agent launch, before Claude saw the prompt. Four sites now follow one rule: the
  outermost token is POSIX-quoted, because ghostty's bash wrapper is what strips
  it. The three tests that stayed green through all of this checked the quote
  style itself; they are replaced by a harness that runs a generated command
  through ghostty's real wrapper and asserts what the child's argv contains.
* **agent:** option parsing ends before the seeded prompt. Claude Code's
  `--mcp-config` is variadic and consumes every following argument until the next
  option, including the positional initial prompt — so the CLI died opening a
  ~2KB prompt as a config path before any session existed, and every
  prompt-seeded launch failed and lost its prompt whenever agent IPC was on. The
  prompt now emits its own `--`, so an option added between them cannot reopen
  the hole.
* **sidebar:** the GitHub branch button appears without `gh` and without a
  visited project overview. It was gated on a cached GitHub URL written only by
  a refresher that runs from three views the sidebar never draws, and whose other
  fallback is keyed by the project's *checkout* — so a container-layout project
  had a GitHub remote and no GitHub URL at the same time, for the whole session,
  and the feature shipped invisible. One `git remote get-url origin` in the
  path-validity sweep now fills both facts, keyed by `directory`.
* **sidebar:** a click on a workstream's name selects it. The name carried a
  double-tap rename gesture, and a SwiftUI gesture inside the row swallows
  mouse-down within the label's own bounds — so the one part of the row users aim
  at was the one part that did nothing. Rename is now armed only on the
  already-selected row, which also makes double-clicking an unselected workstream
  select it rather than rename it, the Finder and Xcode pattern.
* **context-meter:** a 1M session is measured against a 1M window. The `[1m]`
  marker appears in no transcript Claude Code has ever written — it records the
  resolved model — so the extended-window branch was unreachable and a 133.5k
  Opus session read as 66% where Claude Code said 13%. The marker survives only
  in the model *selection*, which is where Claude Code itself looks, and it may
  widen a window only when it names the same model family the transcript
  recorded.
* **changes:** the diff cache notices an edit that leaves the line counts alone.
  The fingerprint was HEAD's SHA plus a hash of `git diff --stat`, which reports
  counts — so renaming an identifier, rewriting a line or swapping two lines did
  not move it, and the tab went on rendering the pre-edit diff until Refresh was
  pressed. It now folds in `git hash-object` over every path whose working-tree
  content the SHA does not already pin.
* **github:** both PR refreshers agree on what an absent PR means. They asked
  `gh` the same question and drew opposite conclusions from a branch missing from
  the answer; the bulk refresher deleted the cached PR, while its sibling refused
  to and said why — the PR may simply be older than the 100-item window. Opening
  Project Overview dropped the key and nothing put it back, so the badge stayed
  blank and the action menu offered **Create PR** for a branch that already had
  one. Absence is now a question rather than an answer, asked in one place both
  refreshers call.
* **tabs:** the tab strip's scroll arrows report its actual position.
  `scrollOffset` was declared and read and written nowhere, so it sat at its
  initial `0` for the life of the view: the left chevron never appeared however
  far right the strip was scrolled, and the right chevron never went away at the
  end of it.
* **process-compose:** Start refuses an `execute` namespace no process declares,
  and says why. `up -n execute` against an undeclared namespace neither fails
  nor exits — measured against v1.122.0, it idles indefinitely with no output —
  so Start opened a TUI with an empty process list and Stop as the only way out.
  The refusal lives in `RunCommandPlan.plan` rather than in the command builder,
  because `canRun` is what enables the Start button and deciding it later would
  leave the button enabled over a run that does nothing. It fires on `.empty`
  only, never on a config that could not be read, since a failure to parse must
  not become a permanently dead Start button. `ExecutionTabView` renders the
  reason, which is what makes the refusal safe: it is the silence, not the skip,
  that was the problem.
* **dev:** `./scripts/dev.sh release` pins `ARCHS=arm64`, as CI does. Without it
  a Release build takes `ARCHS_STANDARD` and the x86_64 half fails to link on
  every `ghostty_*` symbol, because `libghostty.a` is a thin arm64 archive — so
  the command had been failing outright rather than producing a wider binary.

* **git:** new worktrees are cut from origin's tip, not a stale local branch.
  `createWorktree` fetched the base branch and then ran `worktree add -b <ws>
  <dir> main` — but the fetch only ever writes `refs/remotes/origin/main`, while
  the bare name resolves `refs/heads/main` first, and in the container layout
  that ref is the trunk checkout's own branch, which moves only when somebody
  pulls. So the fetch updated a ref the `worktree add` never read, and every
  workstream started from wherever local main was last pulled. Both the in-code
  comment and AGENTS.md claimed the fetch prevented exactly that.
* **ipc:** the MCP helper no longer replays a tool call that timed out. One 15s
  receive timeout covered every tool, over a comment claiming every handler is
  sub-millisecond — true of the messaging six and false of `create_workstream`,
  which does not answer until `git worktree add` has. Past 15s the helper read
  that as a dead app, reconnected to the *same* still-running app, re-registered
  under a new peer id and re-sent the call: a generated name produced two
  workstreams, two worktrees and two branches, while an explicit name produced a
  refusal from the replay reported to a caller whose workstream had in fact been
  created. Reproduced twice under load. Deadlines are now per tool, a timeout is
  distinguished from a disconnection by errno rather than inferred, and a replay
  is gated on idempotence.
* **process-compose:** approval records the config bytes the user reviewed, not
  the ones on disk when the button was pressed. The pane read and displayed the
  config on appear while `ScriptTrust.approve` re-read it on the click, and the
  gap between the two is unbounded — the pane can sit open for minutes, and the
  coding agent writes in that same worktree. A config rewritten in that window
  was fingerprinted as approved and handed straight to `bootstrap`, which runs
  unattended: the one outcome the pane exists to prevent. The refusal is now
  returned rather than discardable, and there is no overload that approves
  whatever is on disk, so a future call site cannot reintroduce the ungated
  write.
* **process-compose:** an `execute` selection no longer inverts into the whole
  namespace. Trailing process names beginning with `-` are dropped as a
  flag-injection guard, and nothing on the execute side composed with it — a
  process named `-web` is legal YAML, so it was offered in the checklist, stored
  verbatim, and then dropped *after* the "is the selection empty" test. Selecting
  only that one therefore ran `up -n execute` with no names, which starts
  everything. This mirrors the fix the verify side already had: one copy of the
  filter, called both where the checkbox is offered and where the run resolves,
  so Start reached from the palette does not depend on the checklist having
  rendered.
* **editor:** the switch-file alert's Save no longer discards the edits it just
  saved. `saveFile()` returned Void, so the alert awaited it and navigated
  regardless — a write that failed on a read-only file, permissions or a full
  disk only set an error, and navigation then replaced the Monaco model with the
  next file's contents from disk. The save outcome is now a value the navigation
  decision is taken from, exhaustively, and the error goes to its own channel
  rather than to the one whose overlay would cover the unsaved text and leave
  navigating — the thing that destroys it — as the only way back.
* **editor:** both retain cycles that stranded the Monaco WebView are broken,
  and both of the diff view's. The editor bridge leaked itself, its WKWebView
  and every Monaco model for the life of the process — ~17 MB per workstream
  that ever opened an editor tab, held long after the workstream was purged. The
  diff side had the same queued-op cycle plus a worse one: `ChangesView` is a
  struct, so three closures it installs as stored properties of the bridge
  captured a copy of the bridge reference back. That one needs no failure to
  reach — it is installed on every load and every refresh, on the path every
  user takes.
* **terminal:** the old ghostty surface is freed when an agent respawns. The
  respawnable branch dropped the closed view from its map and built a
  replacement without destroying it, and the view registry holds views strongly
  — so the old view never deinited and `ghostty_surface_free` never ran. Every
  Coding Agent exit, by Ctrl+D or a crash, permanently leaked one Metal-backed
  surface.
* **terminal:** the libghostty runtime callbacks hop to the main actor before
  touching surface state. They run on whatever thread a surface's IO loop is on,
  and the title branch read the view registry synchronously while the main
  thread mutates it — a torn read of a Swift Dictionary mid-resize is a crash or
  garbage, not a stale value. The registry is now main-actor isolated, so that
  is enforced by the compiler rather than by remembering. Two deferred pointers
  were also use-after-free: a reload-config that fired a runloop turn later with
  no liveness check, and a close that unwrapped a raw `userdata` the same way. A
  settings respawn, a purge or an agent exit in between is freed memory; both now
  re-check liveness against the registry before using the pointer.
* **git:** the "Pull failed" alert can be dismissed. A SwiftUI alert grows to fit
  its message with no clamp and no scroll, and `git pull --ff-only` refusing over
  150 locally-modified files names every one of them — the panel then measured
  2574pt on a 1084pt screen, with the OK button off the bottom edge and no way to
  close it. A single 8000-character line does the same thing, so a line budget
  alone does not bound it. The message now keeps the first six lines and the last
  three behind an elision marker, with a character backstop: git puts the
  diagnosis first and the instruction last, so trimming one end drops half of
  what the user needs to act on.
* **setup:** `scripts/setup.sh` resolves the repository root instead of
  taking the first worktree `git worktree list` reports, which in the container
  layout is the `.bare` directory itself. `.bare/ghostty` does not exist, so the
  guard was false and the whole submodule-init and symlink block was skipped
  without a word — `dev.sh build` then died with a misleading "cd ghostty && zig
  build" hint. The block was also conflating two lookups: the shared build
  artifacts live at the container level, while a `--reference` needs an
  initialized ghostty repo, which exists only inside some checkout. They are now
  separate, the links are made on every run rather than gated behind the init,
  and the reference is tried only against durable candidates — without
  `--dissociate` the alternates file is a hard dependency on whatever it names,
  so referencing a sibling worktree would corrupt this one when that sibling is
  purged.

### Performance

* **git:** `defaultBranch(at:)` is cached per directory inside `Git.Operations`.
  Resolving it costs up to six sequential probes and the answer is a property of
  the repository, but its three comparison sites are each called per *worktree*:
  twelve workstreams in two projects meant ~72 subprocesses a tick resolving two
  strings. The cache lives there rather than in `AppEnvironment` because half the
  callers structurally cannot reach a `@MainActor` type. It deliberately does not
  cache the literal `"HEAD"`, which is the sentinel for "resolved nothing".

### Refactoring

* **workspace:** the Environment tab is now the Execution tab. "Environment" was
  already this codebase's word for two other things — the env-var machinery and
  the Settings pane listing detected tools — and "Execution" names what the tab
  does. Settings → Environment is untouched. Two persisted ids reset once, both
  self-healing: a workstream last on Environment reopens on Info, and the
  palette's frequency count for that one command starts over.
* **execution:** the run controls are one left-aligned group in the upper left —
  the dev command, then the checklist of what Start will run, then the buttons
  that run it. They had been spread across three places whose visibility changed
  with the run state, so pressing Start moved the buttons from the middle of the
  pane to a bar at the top.

### Build System

* a local Release build is stamped from `git describe` instead of reporting the
  committed `0.0.0-dev` placeholder, so a build somebody installs into
  `/Applications` can be identified later. `CFBundleVersion` takes only the
  `X.Y.Z` core because it must be period-separated integers; the suffix naming
  the commit rides on `CFBundleShortVersionString`, which is what the app
  displays. `project.yml` is restored from a copy rather than with `git checkout
  --`, including on the rejection path, so an uncommitted edit to it is never
  discarded.
* the stamp's commit count is `--first-parent`, so it means "PRs merged since the
  tag". Plain `git describe` counts every commit that arrived inside a merged PR
  branch too, which described three days and 27 merges past v0.2.1 as
  `0.2.1-95` — a number that reads like months of history and tells a reader
  nothing they can act on.

## [0.2.1](https://github.com/phaedryx/atelier/compare/v0.2.0...v0.2.1) (2026-09-09)

### ⚠ BREAKING CHANGES

* **`Project.directory` is the repository's home again, not its default
  checkout.** In the `.bare` container layout it now names the container — the
  directory holding `.bare`, the default checkout and every workstream worktree
  as peers — and `Project.checkout` names the worktree that stands in for it
  wherever git needs one. Registering a container resolved *forward* to
  `<container>/<wt.default>` since 0.2.0, which meant "project directory" named
  the container in the README and the checkout in the code. Three consequences:

  - A `process-compose.yaml` or `ports.yml` placed where the README says —
    beside `.bare` and the worktrees — is finally found. It was being looked for
    in the default checkout, so the Environment tab reported "Nothing to start"
    for a project that had one.
  - `ScriptTrust` keys config approvals by the project directory, so existing
    approvals no longer match and a repository-provided config asks once more.
    `isApproved` fails closed, so nothing runs unapproved in the meantime.
  - `ATELIER_PROJECT_DIR`, the project row's Reveal in Finder / Open in External
    Terminal / Copy Path, and the remove dialog's path all name the container
    now. `ATELIER_WORKTREE_DIR` is unchanged.

  Stored projects are migrated on load: a `directory` that is a linked worktree
  inside a `.bare` container it demonstrably belongs to is hoisted to the
  container, with the old value kept as the checkout. The load path is
  filesystem-only and never runs git, so the two cohorts it cannot settle — a
  project registered *before* 0.2.0, which already stores the container but has
  no checkout recorded, and one whose layout it cannot prove — are repaired
  instead the next time the repository is added, where both halves have already
  been resolved.

### Features

* **process-compose:** a worktree's `bootstrap` namespace can be run again, from
  a Rerun button on the Info tab's Setup section or from the command palette's
  **Rerun Bootstrap**. It ran exactly once, at worktree creation, and there was
  no way to ask for it a second time — so a config edited afterwards, a
  `process-compose` installed afterwards, the integration switched on
  afterwards, or a `bootstrap` that failed halfway were all dead ends for the
  life of the worktree. The Setup section now always renders and every setup
  state says something, including the two that used to render nothing: a
  successful bootstrap, and the `.idle` that every workstream reports after a
  relaunch. Rerun is refused only while a bootstrap is already in flight;
  every other reason it might do nothing is reported in the row above it
  instead of swallowed.
* **process-compose:** the "processes to start" checklist sits directly above
  the Start button, as a plain vertical column with one process per line. It was
  an adaptive grid in a full-width band at the top of the Environment pane,
  where it read as more configuration beside "Dev command" and was a
  pane-height away from the button it chooses for. The heading is gone — a
  column of checkboxes above Start needs no label saying what it is — and so is
  the **All** button, which was a shortcut for what checking every box already
  does. Past eight processes the list scrolls instead of growing, so no config
  can walk Start down the pane.

### Bug Fixes

* **workspace:** the Environment tab is the only tab whose close stops the run.
  Closing a browser tab used to stop it too — the check that decided this asked
  "are there any browser tabs left?", which could not see an open Environment
  tab, so closing the last browser killed a run that tab was still listing, and
  set `runStoppedManually` on the way out so the tmux session was not restored
  on the next launch either. Terminal, browser and editor tabs now close without
  touching the processes; only the Environment tab, the pane that lists them and
  carries Stop, still stops them. Opening a browser tab still *starts* the dev
  server: a browser with nothing serving it is a page that cannot load, and the
  last browser closing says nothing about whether the server is still wanted.
* **process-compose:** in the `.bare` container layout, a config in the project
  directory is marked as the user's own rather than the repository's, and that
  is now true of it: the container sits outside git, where before the project
  directory was the checkout's root and a committed config there was reported as
  user-placed. **This does not extend to an ordinary clone**, whose project
  directory still *is* the checkout's root while its workstream worktrees live
  under `~/.atelier/worktrees` — `ProcessCompose.Config.locate` classifies by
  location alone, so a committed config at the root of such a repository is
  still treated as user-placed and its `bootstrap` and `dispose` still run
  without approval. That is untouched here and wants its own fix.
* **process-compose:** Start reclaims this workstream's execute socket when a
  server is still bound to it, instead of failing at the end of the run.
  `process-compose up` refuses a socket another server holds — and in the chained
  `prepare && execute` it refuses *after* prepare, so the whole phase (an
  install, a package build, a bundle install) was paid for before the user was
  told about a unix socket. `stopRun` kills the tmux session without calling
  `down`, so a server can outlive the run Atelier believes it stopped; a crash
  or a quit that races `stopAllServers` leaves one too. A leftover socket *file*
  is deliberately untouched, since process-compose overwrites one.
* **process-compose:** Rerun goes through Start rather than inlining its own
  copy of it, so it reclaims the socket too. Rerun kills the tmux session and
  runs `up` again on the same socket, which is the likeliest way to strand a
  server and hit the failure above.
* **archive:** the purge guard refuses the project's checkout as well as its
  directory. Neither is ever a workstream, and naming only one left the other
  destroyable depending on which the caller passed.

## [0.2.0](https://github.com/phaedryx/atelier/compare/731cc14...v0.2.0) (2026-08-31)

The first Atelier release: everything since the hard fork. The theme is
subtraction — several upstream features were removed outright — plus a
workspace rewrite and agent-facing additions built on top of it.

### ⚠ BREAKING CHANGES

* The app, bundle ID, URL scheme, and helper binaries are all renamed. Bundle ID
  is now `com.github.phaedryx.atelier`, the URL scheme is `atelier://`, worktrees
  live in `~/.atelier/worktrees/`, and the helpers are `atelier-run` /
  `atelier-hook` / `atelier-mcp`. Settings and project lists stored under the old
  identifiers are not migrated.
* **cli:** the command is now `atl`, not `atelier` ([#11](https://github.com/phaedryx/atelier/pull/11)).
* **Spaces are gone.** Projects are a flat list again; `Project.spaceID` and the
  sidebar switcher were removed ([#6](https://github.com/phaedryx/atelier/pull/6)).
* **OpenCode support is gone**, along with the `CodingHarness` abstraction and the
  pixel avatars. Claude Code is assumed everywhere; a workstream no longer records
  which agent it runs ([#9](https://github.com/phaedryx/atelier/pull/9)).
* **Agent Teams are gone.** Inter-agent messaging is atelier-ipc only
  ([#10](https://github.com/phaedryx/atelier/pull/10)).
* **No update checking.** The release poller, update badge, and Sparkle stub were
  all removed; upgrade via Homebrew or GitHub Releases
  ([#14](https://github.com/phaedryx/atelier/pull/14)).
* Non-English locales and the language picker were dropped. Strings still go
  through `Localizable.strings`, so adding a locale back is a data-only change
  ([#4](https://github.com/phaedryx/atelier/pull/4)).

### Features

* hard fork Factory Floor as Atelier ([731cc14](https://github.com/phaedryx/atelier/commit/731cc14))
* **ipc:** let agents in a project message each other, over a loopback listener and
  an `atelier-mcp` stdio helper ([#7](https://github.com/phaedryx/atelier/pull/7))
* **workspace:** extract `WorkspaceModel` as the single home for tab state, and add
  the extension system behind it — tab kinds, the Environment tab, and the command
  palette ([#12](https://github.com/phaedryx/atelier/pull/12))
* **sidebar:** inline workstream rename with Cmd+Shift+R
  ([#13](https://github.com/phaedryx/atelier/pull/13))
* **sidebar:** show Claude plan usage above the sidebar controls
  ([#15](https://github.com/phaedryx/atelier/pull/15))
* **settings:** tabbed settings panes, and stored prompts that run from the command
  palette into the Coding Agent ([#17](https://github.com/phaedryx/atelier/pull/17))
* **changes:** line-anchored review comments on diffs, submitted to the Coding Agent
  as one block ([#18](https://github.com/phaedryx/atelier/pull/18))
* **sidebar:** reflect branch renames immediately instead of on the 15s poll
  ([#20](https://github.com/phaedryx/atelier/pull/20))
* new app icon artwork ([#16](https://github.com/phaedryx/atelier/pull/16),
  [#19](https://github.com/phaedryx/atelier/pull/19))
* **credits:** move attribution out of the sidebar and into About
  ([#8](https://github.com/phaedryx/atelier/pull/8))

### Bug Fixes

* make the release build compile, and drop the dead website deploy ([0939682](https://github.com/phaedryx/atelier/commit/0939682))
* **ci:** make the test suite actually run — the scheme was selecting no tests, so
  `xcodebuild` reported success over zero tests ([#5](https://github.com/phaedryx/atelier/pull/5))
* **ci:** require an explicit version for local releases, and restore `project.yml`
  afterwards ([83309a4](https://github.com/phaedryx/atelier/commit/83309a4))

### Build System

* replace release-please with tag-driven releases ([8cdcf77](https://github.com/phaedryx/atelier/commit/8cdcf77))
* remove the PR title check, automated PR review, and reporter thank-you workflows ([cfff9dc](https://github.com/phaedryx/atelier/commit/cfff9dc))

### Documentation

* rewrite the README for the fork ([41992c6](https://github.com/phaedryx/atelier/commit/41992c6))

## [0.1.79](https://github.com/alltuner/factoryfloor/compare/v0.1.78...v0.1.79) (2026-07-30)


### Bug Fixes

* **ci:** keep appcast history when a previous release has no assets ([#492](https://github.com/alltuner/factoryfloor/issues/492)) ([92eae05](https://github.com/alltuner/factoryfloor/commit/92eae051519c7e4520f17ce8b58c34ee615cbc86))
* **i18n:** add the missing German setup gate strings ([#493](https://github.com/alltuner/factoryfloor/issues/493)) ([fe042f2](https://github.com/alltuner/factoryfloor/commit/fe042f286f12d70cc4b1102244c9ff493bc968fc))


### Documentation

* credit the script approval fix in the changelog ([c5614bb](https://github.com/alltuner/factoryfloor/commit/c5614bbd29728ecd007f2988e89e5507ad80ec12))
* fix the reporter credit links in the changelog ([e482665](https://github.com/alltuner/factoryfloor/commit/e48266578eff6a0212d1343323d9bcf46878e879))


### CI/CD

* **website:** generate the German changelog page ([e049960](https://github.com/alltuner/factoryfloor/commit/e0499609660b09e91cb726cb5dbd1db4a11f81b2))

## [0.1.78](https://github.com/alltuner/factoryfloor/compare/v0.1.77...v0.1.78) (2026-07-30)


### Security

* **Repository-provided `setup`, `run` and `teardown` commands now require your approval before they run.** Earlier versions ran `setup` automatically the first time a workstream's workspace opened, and `teardown` automatically when a workstream was archived, with its output discarded. Neither asked for approval, so adding an untrusted repository and creating a workstream for it could execute a command that the repository supplied, under your user account, with no prompt. Advisory: GHSA-923q-2hmp-prq3 (High, CVSS 7.8).
* The workspace now shows every command and the config file it was read from, and runs nothing until you approve it. Approval is bound to the command text, so an edited config is presented for approval again rather than inheriting the earlier decision, and it can be withdrawn from the Info tab. Repositories you had already added are not carried over; they are presented for approval the next time you create a workstream.
* Reported by AI Census Labs, https://github.com/aicensus-labs, and Junjie He, https://github.com/glmgbj233. Thank you both.


### Bug Fixes

* **build:** restore ghostty submodule gitlink ([233c9c8](https://github.com/alltuner/factoryfloor/commit/233c9c848cdb35f51cf453a609d13614bad57b83))

## [0.1.77](https://github.com/alltuner/factoryfloor/compare/v0.1.76...v0.1.77) (2026-07-30)


### Bug Fixes

* **scripts:** require approval before running repository-provided commands ([a53903a](https://github.com/alltuner/factoryfloor/commit/a53903ae4426995c2b260aff580540c834d70834))

### Note

* This version has no downloadable build, because its release build failed. The same fix ships in 0.1.78, which is the first installable release carrying it.

## [0.1.76](https://github.com/alltuner/factoryfloor/compare/v0.1.75...v0.1.76) (2026-05-29)


### Features

* **telemetry:** enrich Umami payloads and broaden tracked events ([#450](https://github.com/alltuner/factoryfloor/issues/450)) ([7648189](https://github.com/alltuner/factoryfloor/commit/7648189bd5caa57fa884d9d499d79ce448b89e43))


### Bug Fixes

* **deps:** update monaco-vscode to v31 ([#459](https://github.com/alltuner/factoryfloor/issues/459)) ([f1b1347](https://github.com/alltuner/factoryfloor/commit/f1b1347afb2b7a6694181279cad1e1200c1c2875))
* **deps:** update monaco-vscode to v33 ([#471](https://github.com/alltuner/factoryfloor/issues/471)) ([8ecc30e](https://github.com/alltuner/factoryfloor/commit/8ecc30e17e3f81e733805082ad9dc3c2d8c828dd))
* enable extended-keys in tmux config for Shift+Enter support ([#441](https://github.com/alltuner/factoryfloor/issues/441)) ([4e54e75](https://github.com/alltuner/factoryfloor/commit/4e54e75d46b9223f599fb8cded1d2e873695712f))
* propagate window resize to Ghostty ([#443](https://github.com/alltuner/factoryfloor/issues/443)) ([93f4da1](https://github.com/alltuner/factoryfloor/commit/93f4da143fa6a3937e95509484b58a059111afb7))
* sync IME preedit state with libghostty ([#458](https://github.com/alltuner/factoryfloor/issues/458)) ([a582cc2](https://github.com/alltuner/factoryfloor/commit/a582cc2048eb715576d86afb0a25c112c372d153))
* **terminal:** restore scrollback by reverting tmux alternate-screen overrides ([#479](https://github.com/alltuner/factoryfloor/issues/479)) ([e6491c7](https://github.com/alltuner/factoryfloor/commit/e6491c72ff3c9827512a0a7b8772b75aee2fd110)), closes [#395](https://github.com/alltuner/factoryfloor/issues/395)


### Performance

* reduce SwiftUI main-thread churn from AppEnvironment ([#453](https://github.com/alltuner/factoryfloor/issues/453)) ([6d16635](https://github.com/alltuner/factoryfloor/commit/6d1663532cc75f06bbc0597ef74510b747b74498))


### Miscellaneous

* **deps:** update astral-sh/setup-uv action to v8 ([#452](https://github.com/alltuner/factoryfloor/issues/452)) ([76752aa](https://github.com/alltuner/factoryfloor/commit/76752aa880890af7aab05ad6b243cd7f50b4b482))
* **deps:** update dependency macos to v26 ([#472](https://github.com/alltuner/factoryfloor/issues/472)) ([411d724](https://github.com/alltuner/factoryfloor/commit/411d724388c200f0b70279e5584aa3196b410264))
* **deps:** update dependency sentry to v9.10.0 ([#446](https://github.com/alltuner/factoryfloor/issues/446)) ([1917c85](https://github.com/alltuner/factoryfloor/commit/1917c85b6be8712bc344a8c5fbcbce0ad5bc2485))
* **deps:** update dependency sentry to v9.11.0 ([#456](https://github.com/alltuner/factoryfloor/issues/456)) ([4fbd7da](https://github.com/alltuner/factoryfloor/commit/4fbd7da9ac051c60ce05be24e38ef3748a084ea1))
* **deps:** update dependency sentry to v9.12.0 ([#460](https://github.com/alltuner/factoryfloor/issues/460)) ([dca1ee8](https://github.com/alltuner/factoryfloor/commit/dca1ee867bb0d0f7836f96dea0f53253362deae8))
* **deps:** update dependency sentry to v9.15.0 ([#464](https://github.com/alltuner/factoryfloor/issues/464)) ([dddafad](https://github.com/alltuner/factoryfloor/commit/dddafadd8cd762278c57670971bf2d6df8cbb2d2))
* **deps:** update dependency sparkle to v2.9.1 ([#445](https://github.com/alltuner/factoryfloor/issues/445)) ([18bcdd6](https://github.com/alltuner/factoryfloor/commit/18bcdd6782f23a6eeebf5197438cbcebfabf90ae))
* **deps:** update dependency sparkle to v2.9.2 ([#475](https://github.com/alltuner/factoryfloor/issues/475)) ([f90feab](https://github.com/alltuner/factoryfloor/commit/f90feabc40e4c9c50555e93cf73371b15317caf5))
* **deps:** update dependency swift-cmark to v0.7.1 ([#447](https://github.com/alltuner/factoryfloor/issues/447)) ([b278da9](https://github.com/alltuner/factoryfloor/commit/b278da914d2d975dd84e36e27474d7dc97852624))
* **deps:** update dependency swift-cmark to v0.8.0 ([#466](https://github.com/alltuner/factoryfloor/issues/466)) ([f3b9845](https://github.com/alltuner/factoryfloor/commit/f3b9845d89b8d89e320fcaea66d1c0de2a35e45f))
* **deps:** update googleapis/release-please-action action to v5 ([#455](https://github.com/alltuner/factoryfloor/issues/455)) ([bae2bc3](https://github.com/alltuner/factoryfloor/commit/bae2bc332407cb431ab8e55353532aaf4a733962))
* **main:** release 0.1.76 ([#448](https://github.com/alltuner/factoryfloor/issues/448)) ([18cbecb](https://github.com/alltuner/factoryfloor/commit/18cbecb60dc32e0c0ca04bb20a9455091540917e))


### CI/CD

* allow revert as a conventional PR title type ([#463](https://github.com/alltuner/factoryfloor/issues/463)) ([009971c](https://github.com/alltuner/factoryfloor/commit/009971c7d6a765f7f4669cd0a2c2b06c2cca1a79))
* replace deprecated Node 20 actions with controlled install steps ([#478](https://github.com/alltuner/factoryfloor/issues/478)) ([865cdb2](https://github.com/alltuner/factoryfloor/commit/865cdb2d29944df379547a1780af95af1c3651b6)), closes [#151](https://github.com/alltuner/factoryfloor/issues/151) [#229](https://github.com/alltuner/factoryfloor/issues/229)
* revert release runners to macos-15 ([#480](https://github.com/alltuner/factoryfloor/issues/480)) ([b90489a](https://github.com/alltuner/factoryfloor/commit/b90489ac29ef40498f8890d8939143c8b603a60d))
* validate PR titles as conventional commits ([#462](https://github.com/alltuner/factoryfloor/issues/462)) ([5207d20](https://github.com/alltuner/factoryfloor/commit/5207d2030937c3c3478441acf862baea984dbd71))

## [0.1.75](https://github.com/alltuner/factoryfloor/compare/v0.1.74...v0.1.75) (2026-04-13)


### Bug Fixes

* **deps:** update dependency monaco-editor to v30.0.1 ([#434](https://github.com/alltuner/factoryfloor/issues/434)) ([972fa25](https://github.com/alltuner/factoryfloor/commit/972fa25353350dd9e484b555c50dd64894dd9587))
* group Monaco VSCode packages in Renovate config ([#439](https://github.com/alltuner/factoryfloor/issues/439)) ([02e9569](https://github.com/alltuner/factoryfloor/commit/02e9569ad980d3c61070dd9b25da826353746b36)), closes [#436](https://github.com/alltuner/factoryfloor/issues/436)


### Miscellaneous

* **deps:** update actions/upload-pages-artifact action to v5 ([#437](https://github.com/alltuner/factoryfloor/issues/437)) ([5b2ad22](https://github.com/alltuner/factoryfloor/commit/5b2ad2242f293817aced382b3386d9b08ce26aa1))
* **deps:** update dependency vite to v8 ([#435](https://github.com/alltuner/factoryfloor/issues/435)) ([4fac286](https://github.com/alltuner/factoryfloor/commit/4fac286452035f0e92f1f1ff9e325f9ee717a587))

## [0.1.74](https://github.com/alltuner/factoryfloor/compare/v0.1.73...v0.1.74) (2026-04-13)


### Bug Fixes

* **deps:** update dependency @codingame/monaco-vscode-standalone-typescript-language-features to v30.0.1 ([#427](https://github.com/alltuner/factoryfloor/issues/427)) ([0f8f342](https://github.com/alltuner/factoryfloor/commit/0f8f3425148fcbebc43f60fbc66a630d807425c6))
* **deps:** update dependency @codingame/monaco-vscode-textmate-service-override to v30.0.1 ([#428](https://github.com/alltuner/factoryfloor/issues/428)) ([bdaf790](https://github.com/alltuner/factoryfloor/commit/bdaf79023b939604603c78b6a21b0ee51332b225))
* **deps:** update dependency @codingame/monaco-vscode-theme-service-override to v30.0.1 ([#432](https://github.com/alltuner/factoryfloor/issues/432)) ([cbb8137](https://github.com/alltuner/factoryfloor/commit/cbb8137e5831b987d034287f7f3d4f678204d30f))


### Refactoring

* rebuild Sparkle changelog from CHANGELOG.md on every release ([#430](https://github.com/alltuner/factoryfloor/issues/430)) ([51d9c92](https://github.com/alltuner/factoryfloor/commit/51d9c922f2e8a5823fe95a0c46a0d058b324f53c))

## [0.1.73](https://github.com/alltuner/factoryfloor/compare/v0.1.72...v0.1.73) (2026-04-13)


### Bug Fixes

* deduplicate versions and filter noise in Sparkle changelog ([#425](https://github.com/alltuner/factoryfloor/issues/425)) ([30c48d9](https://github.com/alltuner/factoryfloor/commit/30c48d985ac3005582e8257862e8df4e2114089d))

## [0.1.72](https://github.com/alltuner/factoryfloor/compare/v0.1.71...v0.1.72) (2026-04-13)


### Bug Fixes

* **ci:** download appcast from previous release, not latest ([#423](https://github.com/alltuner/factoryfloor/issues/423)) ([062b328](https://github.com/alltuner/factoryfloor/commit/062b328ed43e0db770fdb8f3b67e0fe644c9f405))
* **deps:** update dependency @codingame/monaco-vscode-standalone-html-language-features to v30.0.1 ([#420](https://github.com/alltuner/factoryfloor/issues/420)) ([20517fd](https://github.com/alltuner/factoryfloor/commit/20517fd05a4054ceca73154cf61b527a1d260a31))
* **deps:** update dependency @codingame/monaco-vscode-standalone-json-language-features to v30.0.1 ([#421](https://github.com/alltuner/factoryfloor/issues/421)) ([821c6b6](https://github.com/alltuner/factoryfloor/commit/821c6b6c28e64f1a044a15d76a3c5a662dd7a65f))
* DMG skyline clipped by Finder status bar ([#424](https://github.com/alltuner/factoryfloor/issues/424)) ([c087cb9](https://github.com/alltuner/factoryfloor/commit/c087cb9ede4313aaa3f0f6fcb21739cf73ffc2b3))

## [0.1.71](https://github.com/alltuner/factoryfloor/compare/v0.1.70...v0.1.71) (2026-04-13)


### Features

* show cumulative changelog in update popover ([#418](https://github.com/alltuner/factoryfloor/issues/418)) ([12caa50](https://github.com/alltuner/factoryfloor/commit/12caa50d83bdcc7e585ec722fd243de1ce8b041d))

## [0.1.70](https://github.com/alltuner/factoryfloor/compare/v0.1.69...v0.1.70) (2026-04-13)


### Bug Fixes

* **ci:** increase Node heap size for Monaco editor build ([#416](https://github.com/alltuner/factoryfloor/issues/416)) ([ed37bdb](https://github.com/alltuner/factoryfloor/commit/ed37bdbf2ee8df457a7a4d967b10a7ed33e24ef9))

## [0.1.69](https://github.com/alltuner/factoryfloor/compare/v0.1.68...v0.1.69) (2026-04-13)


### Bug Fixes

* **ci:** build Monaco editor before xcodegen in release workflow ([#415](https://github.com/alltuner/factoryfloor/issues/415)) ([ff7907f](https://github.com/alltuner/factoryfloor/commit/ff7907fa39f33af6c8c4a289033fae4d91e4f42e))
* **deps:** update dependency @codingame/monaco-vscode-languages-service-override to v30.0.1 ([#412](https://github.com/alltuner/factoryfloor/issues/412)) ([55acef4](https://github.com/alltuner/factoryfloor/commit/55acef4169279f00c1e07ecc04e279cdb655fac7))
* **deps:** update dependency @codingame/monaco-vscode-standalone-css-language-features to v30.0.1 ([#413](https://github.com/alltuner/factoryfloor/issues/413)) ([522052a](https://github.com/alltuner/factoryfloor/commit/522052a7565ada24dcf416d21fb9e4cab0065516))

## [0.1.68](https://github.com/alltuner/factoryfloor/compare/v0.1.67...v0.1.68) (2026-04-13)


### Features

* add activity indicators and compact sidebar layout ([#406](https://github.com/alltuner/factoryfloor/issues/406)) ([e5fcb7e](https://github.com/alltuner/factoryfloor/commit/e5fcb7ee83c61e6eed3e8aa0456c1e9610738364)), closes [#399](https://github.com/alltuner/factoryfloor/issues/399)
* add file editor with Monaco integration ([#389](https://github.com/alltuner/factoryfloor/issues/389)) ([969d5c1](https://github.com/alltuner/factoryfloor/commit/969d5c10e6d9f0b2f5405ed48e5f1b582ca20e8f))
* consolidate GitHub actions into contextual dropdown ([#405](https://github.com/alltuner/factoryfloor/issues/405)) ([fbfaabf](https://github.com/alltuner/factoryfloor/commit/fbfaabff259af0a4e9dd8082131b803b7016f7ee)), closes [#398](https://github.com/alltuner/factoryfloor/issues/398)
* credit contributors in release changelog entries ([#410](https://github.com/alltuner/factoryfloor/issues/410)) ([47817e9](https://github.com/alltuner/factoryfloor/commit/47817e954a90c0bf3b59004341a9986e2d4bf9ba))
* reorganize workspace tabs with Info as first tab ([#407](https://github.com/alltuner/factoryfloor/issues/407)) ([83cacaa](https://github.com/alltuner/factoryfloor/commit/83cacaaa6c989e27d70c8a310fb353decb88674d)), closes [#400](https://github.com/alltuner/factoryfloor/issues/400)


### Bug Fixes

* auto-focus terminal when selecting workstream from sidebar ([#402](https://github.com/alltuner/factoryfloor/issues/402)) ([b87395c](https://github.com/alltuner/factoryfloor/commit/b87395c6cff7f4f33db05a7d6f31d4d092896df3)), closes [#394](https://github.com/alltuner/factoryfloor/issues/394)
* **deps:** update dependency @codingame/monaco-vscode-all-language-default-extensions to v30.0.1 ([#408](https://github.com/alltuner/factoryfloor/issues/408)) ([5b7a85f](https://github.com/alltuner/factoryfloor/commit/5b7a85f79ce63fae62186ac968d98adae574c4e6))
* **deps:** update dependency @codingame/monaco-vscode-api to v30.0.1 ([#409](https://github.com/alltuner/factoryfloor/issues/409)) ([a8e7f45](https://github.com/alltuner/factoryfloor/commit/a8e7f45786c779dab7dc0b2479deaf2898b06e33))
* rename Abandon PR to Close PR to match GitHub terminology ([#403](https://github.com/alltuner/factoryfloor/issues/403)) ([061a6c3](https://github.com/alltuner/factoryfloor/commit/061a6c3e7bff1fb708e5c8c04faee8b6727275f3)), closes [#397](https://github.com/alltuner/factoryfloor/issues/397)
* show correct shortcut numbers on closeable tabs ([#392](https://github.com/alltuner/factoryfloor/issues/392)) ([e9d4c3f](https://github.com/alltuner/factoryfloor/commit/e9d4c3fab3f6d8f55a904f952d75f5a437319459)), closes [#387](https://github.com/alltuner/factoryfloor/issues/387)
* use remote tracking ref for worktree creation instead of updating local main ([#404](https://github.com/alltuner/factoryfloor/issues/404)) ([5da6b98](https://github.com/alltuner/factoryfloor/commit/5da6b98d8eca3903d624e85fc49b61cc3c1686a5)), closes [#393](https://github.com/alltuner/factoryfloor/issues/393)
* **worktrees:** avoid prune prompt for newly created workstreams ([#384](https://github.com/alltuner/factoryfloor/issues/384)) ([a7d89d1](https://github.com/alltuner/factoryfloor/commit/a7d89d14aa5d79aca09124e16675de84300db41a))


### Miscellaneous

* **deps:** update actions/checkout action to v6 ([#390](https://github.com/alltuner/factoryfloor/issues/390)) ([327844d](https://github.com/alltuner/factoryfloor/commit/327844debdff94e6128ac768da378c2c3e5fcdf6))


### Documentation

* document tmux external access for [#396](https://github.com/alltuner/factoryfloor/issues/396) ([#401](https://github.com/alltuner/factoryfloor/issues/401)) ([16af5cf](https://github.com/alltuner/factoryfloor/commit/16af5cfa5b90fb799545464521a6abbb7ae1299d))

## [0.1.67](https://github.com/alltuner/factoryfloor/compare/v0.1.66...v0.1.67) (2026-04-08)


### Features

* add German (de) localization for app and website ([#383](https://github.com/alltuner/factoryfloor/issues/383)) ([20d82a8](https://github.com/alltuner/factoryfloor/commit/20d82a8bf871d281ab2abf7bfcb7d8a775a39227))
* prioritize task description over generated name across all views ([#380](https://github.com/alltuner/factoryfloor/issues/380)) ([45e66d4](https://github.com/alltuner/factoryfloor/commit/45e66d46393ab143aa6ec6fefe60ab8b44cbed7c))
* setup script as blocking gate, tmux restore, menu cleanup ([#382](https://github.com/alltuner/factoryfloor/issues/382)) ([15d74b1](https://github.com/alltuner/factoryfloor/commit/15d74b19c6fbbd8c593e178792d4166fb4a4c7d1))


### Bug Fixes

* remove web-browser entitlement that requires Apple approval ([#378](https://github.com/alltuner/factoryfloor/issues/378)) ([31c0578](https://github.com/alltuner/factoryfloor/commit/31c0578f862b7e49dda044be1f8b7c9a3c2d4456))
* set manual signing and remove redundant debug entitlements ([#381](https://github.com/alltuner/factoryfloor/issues/381)) ([2881455](https://github.com/alltuner/factoryfloor/commit/28814551982b8ce72d4e6fe6cb94aa4a8a06b0c8))

## [0.1.66](https://github.com/alltuner/factoryfloor/compare/v0.1.65...v0.1.66) (2026-04-08)


### Features

* add emdash config support, FF_DEFAULT_BRANCH, and compatibility env var aliases ([#367](https://github.com/alltuner/factoryfloor/issues/367)) ([1bd820c](https://github.com/alltuner/factoryfloor/commit/1bd820c20e85f04b20c649764ce3f2670c590233))
* add setting to restrict agent filesystem writes to worktree ([#358](https://github.com/alltuner/factoryfloor/issues/358)) ([188d1ec](https://github.com/alltuner/factoryfloor/commit/188d1ecc1bf80fe6f7b201dcb2b6a66a7b204a13))
* redesign workstream info page with native macOS grouped form ([#360](https://github.com/alltuner/factoryfloor/issues/360)) ([6ed3ac9](https://github.com/alltuner/factoryfloor/commit/6ed3ac951944ec612e6afaeb21b7f7c3d97cda2f))
* show workstream description tooltip on sidebar hover ([#350](https://github.com/alltuner/factoryfloor/issues/350)) ([a89d090](https://github.com/alltuner/factoryfloor/commit/a89d090e42d35786840de2d211693dddbb47a71a))
* sync terminal color scheme with system dark/light mode ([#362](https://github.com/alltuner/factoryfloor/issues/362)) ([a6dd299](https://github.com/alltuner/factoryfloor/commit/a6dd299c2fc3280d95847df51846fbd8447bae57)), closes [#359](https://github.com/alltuner/factoryfloor/issues/359)
* update main branch and clean up after purging a workstream ([#369](https://github.com/alltuner/factoryfloor/issues/369)) ([f20b13c](https://github.com/alltuner/factoryfloor/commit/f20b13c14f5aed4776cb6315c51bcccd9ea21aeb))


### Bug Fixes

* **browser:** enable passkey support in embedded browser ([#366](https://github.com/alltuner/factoryfloor/issues/366)) ([e940ffa](https://github.com/alltuner/factoryfloor/commit/e940ffac87aa5df41142e19edf05873312a7516c))
* keep workstream views alive across rapid Cmd+[/] switching ([#372](https://github.com/alltuner/factoryfloor/issues/372)) ([48642ab](https://github.com/alltuner/factoryfloor/commit/48642ab80d7cbd348d59e12025e507bb4d1e8120))
* preserve run terminal visibility across workstream switching ([#375](https://github.com/alltuner/factoryfloor/issues/375)) ([2a9d37b](https://github.com/alltuner/factoryfloor/commit/2a9d37b05458076bea9e9449d28d2b58832ee8f0))
* revert ZStack-all-workstreams to single active TerminalContainerView ([#374](https://github.com/alltuner/factoryfloor/issues/374)) ([e68cb0e](https://github.com/alltuner/factoryfloor/commit/e68cb0e2c08845fcb521809e14dabd45a049047f))
* separate debug entitlements to fix ad-hoc signed builds ([#368](https://github.com/alltuner/factoryfloor/issues/368)) ([c155ca4](https://github.com/alltuner/factoryfloor/commit/c155ca4d5a101476452fa3c26b1fa7967782096b))
* toolbar duplication and SourceKit-LSP false positives in worktrees ([#373](https://github.com/alltuner/factoryfloor/issues/373)) ([3bae95b](https://github.com/alltuner/factoryfloor/commit/3bae95b2b6ab81b06ec8fe4a28a44bd1980b2233))
* update stale keyboard shortcut references across UI and docs ([#371](https://github.com/alltuner/factoryfloor/issues/371)) ([911d311](https://github.com/alltuner/factoryfloor/commit/911d31173ee51c842234415d704678b5d7674893))
* **website:** improve footer and nav responsiveness ([#357](https://github.com/alltuner/factoryfloor/issues/357)) ([d96557f](https://github.com/alltuner/factoryfloor/commit/d96557f2e839722a33b8e18f2d96f7591852f929))


### Refactoring

* revamp keyboard shortcuts to follow macOS conventions ([#365](https://github.com/alltuner/factoryfloor/issues/365)) ([c18ef6f](https://github.com/alltuner/factoryfloor/commit/c18ef6f3ec0c1b36a06d92f12541eaaa0545dd17))


### Performance

* instant workstream switching ([#377](https://github.com/alltuner/factoryfloor/issues/377)) ([3f987a9](https://github.com/alltuner/factoryfloor/commit/3f987a94cc22c20004eaf84bba58522f3a042fcf))


### Documentation

* add architecture and security review, updated for v0.1.65 ([#355](https://github.com/alltuner/factoryfloor/issues/355)) ([46013da](https://github.com/alltuner/factoryfloor/commit/46013da22f1782587ff8fb1544a3b428d7b40051))
* add Corner Office and mobile app design docs ([#361](https://github.com/alltuner/factoryfloor/issues/361)) ([e6285a9](https://github.com/alltuner/factoryfloor/commit/e6285a9790442c3b8ec5eb8a7ddf80103d345c5e))
* add translation contribution guide and sponsor page updates ([#356](https://github.com/alltuner/factoryfloor/issues/356)) ([67e4add](https://github.com/alltuner/factoryfloor/commit/67e4addc4faefd733b7d0dba4b25aa6952afc043))

## [0.1.65](https://github.com/alltuner/factoryfloor/compare/v0.1.64...v0.1.65) (2026-04-03)


### Features

* add Open on GitHub button for projects with GitHub remotes ([#330](https://github.com/alltuner/factoryfloor/issues/330)) ([9c7c7f5](https://github.com/alltuner/factoryfloor/commit/9c7c7f5dcd28c12059c16018b6d0f483d4bc175c))
* Cmd+Click opens links in external browser and fix HTTP redirects ([#331](https://github.com/alltuner/factoryfloor/issues/331)) ([599253a](https://github.com/alltuner/factoryfloor/commit/599253a66066cc1ae4b586a3d04392bc7d9f7db2))
* display agent-generated task descriptions in sidebar ([#336](https://github.com/alltuner/factoryfloor/issues/336)) ([6bac1fe](https://github.com/alltuner/factoryfloor/commit/6bac1fe9d625cd9710dd58433f9b79a867cca8b8))
* make run play icons clickable and style center start button ([#328](https://github.com/alltuner/factoryfloor/issues/328)) ([0007372](https://github.com/alltuner/factoryfloor/commit/0007372a18fb6e6a729ec39102602b2340fd8fe2))
* show task description in workstream title subtitle ([#339](https://github.com/alltuner/factoryfloor/issues/339)) ([3b475a9](https://github.com/alltuner/factoryfloor/commit/3b475a9e1de70060033e9257b03c043662e83964))
* **website:** add docs section, issue templates, and improve site navigation ([#342](https://github.com/alltuner/factoryfloor/issues/342)) ([a20d0f0](https://github.com/alltuner/factoryfloor/commit/a20d0f0ce7f38c995cdfed8374e0cba456bd536f)), closes [#338](https://github.com/alltuner/factoryfloor/issues/338)


### Bug Fixes

* re-sort sidebar projects when workstream activity updates lastAccessedAt ([#327](https://github.com/alltuner/factoryfloor/issues/327)) ([0005ed6](https://github.com/alltuner/factoryfloor/commit/0005ed624fc45ad87843a4960e6e59dadfe37c10))
* refresh git repo cache immediately when project is added via drag-drop ([#325](https://github.com/alltuner/factoryfloor/issues/325)) ([6921180](https://github.com/alltuner/factoryfloor/commit/692118070cf0254143ab297151aca7afb2489399))


### Miscellaneous

* ignore dirty state in ghostty submodule ([#346](https://github.com/alltuner/factoryfloor/issues/346)) ([400dcc0](https://github.com/alltuner/factoryfloor/commit/400dcc0f09446047a79716c4dec0918d2ef38e69))


### Documentation

* document Hugo AllTranslations bug in AGENTS.md ([#345](https://github.com/alltuner/factoryfloor/issues/345)) ([abbc136](https://github.com/alltuner/factoryfloor/commit/abbc1365a6bcb9d57c6741f61e418b52e6df5954))
* **website:** translate docs to Catalan, Spanish, and Swedish ([#344](https://github.com/alltuner/factoryfloor/issues/344)) ([b0794b6](https://github.com/alltuner/factoryfloor/commit/b0794b676a85abefbb431bff8a5a80485fb1b2d6)), closes [#340](https://github.com/alltuner/factoryfloor/issues/340)

## [0.1.64](https://github.com/alltuner/factoryfloor/compare/v0.1.63...v0.1.64) (2026-04-03)


### Features

* add Reveal in Finder and Open in External Terminal to sidebar context menus ([#310](https://github.com/alltuner/factoryfloor/issues/310)) ([775e188](https://github.com/alltuner/factoryfloor/commit/775e188b4b85706e59ed70e6782dca4e7b0aef1c))
* adopt existing worktrees as workstreams and enrich worktree status ([#313](https://github.com/alltuner/factoryfloor/issues/313)) ([7f09a3f](https://github.com/alltuner/factoryfloor/commit/7f09a3f4074e802478e4a67be10e551456a179b6))
* background fetch of origin default branch every 2 minutes ([#320](https://github.com/alltuner/factoryfloor/issues/320)) ([cd73dc5](https://github.com/alltuner/factoryfloor/commit/cd73dc5dd8b7ed722e420001834ed1ce8729ffed))
* collapse doc tabs by default and pin to bottom of info views ([#315](https://github.com/alltuner/factoryfloor/issues/315)) ([7c38c6e](https://github.com/alltuner/factoryfloor/commit/7c38c6eb55c50c947a4b07143e35c0cff26e8974))
* detect merged PRs and show archive prompt for completed workstreams ([#316](https://github.com/alltuner/factoryfloor/issues/316)) ([4c062ad](https://github.com/alltuner/factoryfloor/commit/4c062ad5f7b5d2b0a598058b7a6b1df1df346ddc))
* support drag-and-drop of files and text onto embedded terminal ([#312](https://github.com/alltuner/factoryfloor/issues/312)) ([1d568a6](https://github.com/alltuner/factoryfloor/commit/1d568a6602e9368a34396e780a4054e57e5957ab))


### Bug Fixes

* differentiate merged vs open PRs and make PR badges clickable in worktree list ([#321](https://github.com/alltuner/factoryfloor/issues/321)) ([58d9c73](https://github.com/alltuner/factoryfloor/commit/58d9c7385156090d7a329c2c973b076e81735b97))
* Fish 4.0 shell escaping breaks tmux and agent launch ([#324](https://github.com/alltuner/factoryfloor/issues/324)) ([323d136](https://github.com/alltuner/factoryfloor/commit/323d136350d1bd803f446d78031403765acb7b69))
* init ghostty submodule properly instead of symlinking entire directory ([#323](https://github.com/alltuner/factoryfloor/issues/323)) ([702f786](https://github.com/alltuner/factoryfloor/commit/702f7867a634311eeff068e8674480add57da143)), closes [#322](https://github.com/alltuner/factoryfloor/issues/322)
* persist quick action runner across workstream navigation ([#317](https://github.com/alltuner/factoryfloor/issues/317)) ([3c04488](https://github.com/alltuner/factoryfloor/commit/3c0448804f373d5d91d8339be1347b3453cd8940))
* preserve active tab when cycling workstreams with Cmd+Shift+[/] ([#318](https://github.com/alltuner/factoryfloor/issues/318)) ([e4547be](https://github.com/alltuner/factoryfloor/commit/e4547be28a8d708996f2437450518b07588c075c))
* skip submodule dirty checks in git status ([#314](https://github.com/alltuner/factoryfloor/issues/314)) ([8ae6395](https://github.com/alltuner/factoryfloor/commit/8ae6395a24ad4a096a7fc2be8ba95e8f02af2203))

## [0.1.63](https://github.com/alltuner/factoryfloor/compare/v0.1.62...v0.1.63) (2026-04-02)


### Features

* quick actions, workspace UI improvements, and settings redesign ([#307](https://github.com/alltuner/factoryfloor/issues/307)) ([3842c21](https://github.com/alltuner/factoryfloor/commit/3842c21dd4be4877f82ed35b4e232a42b6c34857))


### Bug Fixes

* cache isGitRepo and port state to avoid main-thread I/O in sidebar ([#299](https://github.com/alltuner/factoryfloor/issues/299)) ([1a9999f](https://github.com/alltuner/factoryfloor/commit/1a9999f109d4f1a43480424ea85f95aeb972dc84))
* check Ghostty resources exist before building ([#297](https://github.com/alltuner/factoryfloor/issues/297)) ([c89ca5a](https://github.com/alltuner/factoryfloor/commit/c89ca5a2c1b22b472427a605eadc2d1683bb982c)), closes [#284](https://github.com/alltuner/factoryfloor/issues/284)
* detect CLI tools in fish shell and Nix environments ([#300](https://github.com/alltuner/factoryfloor/issues/300)) ([2c2c5b1](https://github.com/alltuner/factoryfloor/commit/2c2c5b1e624fc284e9d86443b7066c8134e87ba1))
* PR number formatting and worktree zig-out symlink ([#301](https://github.com/alltuner/factoryfloor/issues/301)) ([d9b3a9b](https://github.com/alltuner/factoryfloor/commit/d9b3a9b68fd072a9d545fa254cdccee9111eab12))
* sidebar branch name delay and improve workstream row content ([#306](https://github.com/alltuner/factoryfloor/issues/306)) ([86b83cf](https://github.com/alltuner/factoryfloor/commit/86b83cfa62b70a941db72b16d55fcca5a9756346))


### Miscellaneous

* **deps:** update actions/checkout action to v6 ([#305](https://github.com/alltuner/factoryfloor/issues/305)) ([1dc5605](https://github.com/alltuner/factoryfloor/commit/1dc5605a0cd8212e01b11a3c6575aefa6cdcf5ce))

## [0.1.62](https://github.com/alltuner/factoryfloor/compare/v0.1.61...v0.1.62) (2026-04-01)


### Bug Fixes

* retry GitHub release asset uploads ([#295](https://github.com/alltuner/factoryfloor/issues/295)) ([f37aa7f](https://github.com/alltuner/factoryfloor/commit/f37aa7fbeab771937a8999ae191389a3041ac48d))

## [0.1.61](https://github.com/alltuner/factoryfloor/compare/v0.1.60...v0.1.61) (2026-04-01)


### Bug Fixes

* handle notification delivery callback off main thread ([#293](https://github.com/alltuner/factoryfloor/issues/293)) ([d31f06f](https://github.com/alltuner/factoryfloor/commit/d31f06fcb42113e420fabb820d7104d237026157))

## [0.1.60](https://github.com/alltuner/factoryfloor/compare/v0.1.59...v0.1.60) (2026-04-01)


### Bug Fixes

* remove sendable requirement from notification request protocol ([#291](https://github.com/alltuner/factoryfloor/issues/291)) ([337ff89](https://github.com/alltuner/factoryfloor/commit/337ff893ede250ac3f8ccaa65d863696eaf0b14f))

## [0.1.59](https://github.com/alltuner/factoryfloor/compare/v0.1.58...v0.1.59) (2026-04-01)


### Bug Fixes

* avoid main-actor notification callback crash ([#289](https://github.com/alltuner/factoryfloor/issues/289)) ([ec03f7d](https://github.com/alltuner/factoryfloor/commit/ec03f7d7cd2b1fcce5713de683b84b0060eb2d79))

## [0.1.58](https://github.com/alltuner/factoryfloor/compare/v0.1.57...v0.1.58) (2026-04-01)


### Bug Fixes

* handle notification authorization on main thread ([#287](https://github.com/alltuner/factoryfloor/issues/287)) ([6376d3a](https://github.com/alltuner/factoryfloor/commit/6376d3a78e9a630f0bdf4a4d97811d9c18d0f9aa))

## [0.1.57](https://github.com/alltuner/factoryfloor/compare/v0.1.56...v0.1.57) (2026-04-01)


### Bug Fixes

* **ci:** cache ghostty share dirs needed by xcodegen ([#285](https://github.com/alltuner/factoryfloor/issues/285)) ([7b243c3](https://github.com/alltuner/factoryfloor/commit/7b243c30e3f2d1dd5e1111099f2388e9e8b9177d))

## [0.1.56](https://github.com/alltuner/factoryfloor/compare/v0.1.55...v0.1.56) (2026-04-01)


### Bug Fixes

* align local release script signing with CI workflow ([#282](https://github.com/alltuner/factoryfloor/issues/282)) ([76a0dcf](https://github.com/alltuner/factoryfloor/commit/76a0dcfb7ceaba7d2db25614a1da33d39f3a13d2))
* bundle ghostty terminfo and shell integration in app resources ([#283](https://github.com/alltuner/factoryfloor/issues/283)) ([bd4ea71](https://github.com/alltuner/factoryfloor/commit/bd4ea712cec51ae8d750dfc12afb10500e722eec))
* use local entitlements to bypass library validation in dev release builds ([#280](https://github.com/alltuner/factoryfloor/issues/280)) ([2f8161c](https://github.com/alltuner/factoryfloor/commit/2f8161cb99efb4e811eb58c7582453acbe65a8c2)), closes [#279](https://github.com/alltuner/factoryfloor/issues/279)

## [0.1.55](https://github.com/alltuner/factoryfloor/compare/v0.1.54...v0.1.55) (2026-03-31)


### Bug Fixes

* move notification authorization to applicationDidFinishLaunching ([#277](https://github.com/alltuner/factoryfloor/issues/277)) ([6085ffd](https://github.com/alltuner/factoryfloor/commit/6085ffd0e0ed57d2ec82f579964c4499281285af)), closes [#274](https://github.com/alltuner/factoryfloor/issues/274)

## [0.1.54](https://github.com/alltuner/factoryfloor/compare/v0.1.53...v0.1.54) (2026-03-31)


### Bug Fixes

* dispatch notification authorization handler to main thread ([#275](https://github.com/alltuner/factoryfloor/issues/275)) ([fee40fc](https://github.com/alltuner/factoryfloor/commit/fee40fc4a99acc49d0243ed7d863927af6872202)), closes [#274](https://github.com/alltuner/factoryfloor/issues/274)

## [0.1.53](https://github.com/alltuner/factoryfloor/compare/v0.1.52...v0.1.53) (2026-03-31)


### Features

* auto-fetch origin/main before worktree creation ([#257](https://github.com/alltuner/factoryfloor/issues/257)) ([cfa8dc6](https://github.com/alltuner/factoryfloor/commit/cfa8dc640decdad5d7816f6a3826f79c5370885a)), closes [#253](https://github.com/alltuner/factoryfloor/issues/253)
* handle ghostty desktop notifications and bell actions ([#264](https://github.com/alltuner/factoryfloor/issues/264)) ([fde32f5](https://github.com/alltuner/factoryfloor/commit/fde32f563e40bb00643dc0721043c774b3b1ef04))
* support conductor.json and superset config as script fallbacks ([#261](https://github.com/alltuner/factoryfloor/issues/261)) ([0a4f0bc](https://github.com/alltuner/factoryfloor/commit/0a4f0bc32c522b6053d843df1c3c0cc7f5076894)), closes [#256](https://github.com/alltuner/factoryfloor/issues/256)


### Bug Fixes

* enable desktop notifications by adding UNUserNotificationCenterDelegate ([#269](https://github.com/alltuner/factoryfloor/issues/269)) ([0c5d9f1](https://github.com/alltuner/factoryfloor/commit/0c5d9f14edd352a9f84af8cafa476d2f2fca637f))
* match ghostty trackpad scroll speed and momentum ([#263](https://github.com/alltuner/factoryfloor/issues/263)) ([60996a2](https://github.com/alltuner/factoryfloor/commit/60996a2e26a8fae0df891e51babbfe527a2bba81)), closes [#262](https://github.com/alltuner/factoryfloor/issues/262)
* prevent user tmux config from leaking into sessions ([#272](https://github.com/alltuner/factoryfloor/issues/272)) ([c7ccef9](https://github.com/alltuner/factoryfloor/commit/c7ccef93ed8236a6bcbb8ee277c6c1ffe4fa24b7))
* resolve build error and warnings in ContentView and TerminalApp ([#265](https://github.com/alltuner/factoryfloor/issues/265)) ([06d476d](https://github.com/alltuner/factoryfloor/commit/06d476d7fb54bd2d4d9b643fb13ad378824f93f2))
* respawn agent in tmux mode when process exits ([#267](https://github.com/alltuner/factoryfloor/issues/267)) ([f8e54a1](https://github.com/alltuner/factoryfloor/commit/f8e54a1c32152c064748540ed95550201824706f))
* revert worktree-create hook to symlink only xcframework ([#273](https://github.com/alltuner/factoryfloor/issues/273)) ([9ed32b5](https://github.com/alltuner/factoryfloor/commit/9ed32b5584ba69ce097bb7c8f10123b8a9568151))
* scope tmux respawn hook to agent sessions only ([#268](https://github.com/alltuner/factoryfloor/issues/268)) ([e4b57af](https://github.com/alltuner/factoryfloor/commit/e4b57af886f826acc73b30c1dd4c857ff2d7aaf4))
* show explicit desktop notifications even when app is active ([#266](https://github.com/alltuner/factoryfloor/issues/266)) ([f0b04ca](https://github.com/alltuner/factoryfloor/commit/f0b04caa4ab9bbda5c02b731ecf82184fb2ac301))


### Performance

* show workstream UI instantly during worktree creation ([#258](https://github.com/alltuner/factoryfloor/issues/258)) ([8f31121](https://github.com/alltuner/factoryfloor/commit/8f31121cf49c260b08119c109ab41c1e6c987b85)), closes [#254](https://github.com/alltuner/factoryfloor/issues/254)


### Miscellaneous

* **deps:** update actions/checkout action to v6 ([#271](https://github.com/alltuner/factoryfloor/issues/271)) ([0ac67a2](https://github.com/alltuner/factoryfloor/commit/0ac67a28ac9d8bc53a349db69ec48878434b75c5))


### Documentation

* document .factoryfloor.json script configuration ([#259](https://github.com/alltuner/factoryfloor/issues/259)) ([d52c0a2](https://github.com/alltuner/factoryfloor/commit/d52c0a2878a273c75118b950c7cb295d5c2b334a)), closes [#255](https://github.com/alltuner/factoryfloor/issues/255)

## [0.1.52](https://github.com/alltuner/factoryfloor/compare/v0.1.51...v0.1.52) (2026-03-31)


### Bug Fixes

* create empty initial commit on git init to enable worktrees ([#252](https://github.com/alltuner/factoryfloor/issues/252)) ([656e5f3](https://github.com/alltuner/factoryfloor/commit/656e5f38a80530fa037b898b6a4a2cc4c0703961))
* prefer login shell PATH for tool detection ([#250](https://github.com/alltuner/factoryfloor/issues/250)) ([407683d](https://github.com/alltuner/factoryfloor/commit/407683dccfcb27f3b00f30a989dc0b216a54b331))

## [0.1.51](https://github.com/alltuner/factoryfloor/compare/v0.1.50...v0.1.51) (2026-03-31)


### Bug Fixes

* stop overriding PATH and redirecting stderr in agent launch ([#248](https://github.com/alltuner/factoryfloor/issues/248)) ([cbc1d19](https://github.com/alltuner/factoryfloor/commit/cbc1d194999e706abbbb324dea71330ae5ae46ab))

## [0.1.50](https://github.com/alltuner/factoryfloor/compare/v0.1.49...v0.1.50) (2026-03-31)


### Features

* improve terminal spawning resilience ([#235](https://github.com/alltuner/factoryfloor/issues/235)) ([8313c13](https://github.com/alltuner/factoryfloor/commit/8313c13a03134c3800248c06a520afa7cee73c2d))
* improve update experience for Homebrew users ([#246](https://github.com/alltuner/factoryfloor/issues/246)) ([c4db1d2](https://github.com/alltuner/factoryfloor/commit/c4db1d2b8fce6d2ca8f6967ac2d1a6d54d810418))
* per-workstream debug log files for launches ([#247](https://github.com/alltuner/factoryfloor/issues/247)) ([5c156f5](https://github.com/alltuner/factoryfloor/commit/5c156f5b27d9029d270b71dbd236a7aeab5b7ff0))
* **website:** add download button to /get/ page ([#240](https://github.com/alltuner/factoryfloor/issues/240)) ([3f1b212](https://github.com/alltuner/factoryfloor/commit/3f1b212fdbdd18aee032053a16642271fe793fb8)), closes [#231](https://github.com/alltuner/factoryfloor/issues/231)


### Bug Fixes

* consolidate settings from 7 sections to 4 ([#242](https://github.com/alltuner/factoryfloor/issues/242)) ([9607073](https://github.com/alltuner/factoryfloor/commit/9607073d1155333d6c2270ac61b78b005728f361)), closes [#233](https://github.com/alltuner/factoryfloor/issues/233)
* fade onboarding content so skyline remains visible in small windows ([#245](https://github.com/alltuner/factoryfloor/issues/245)) ([c0b998c](https://github.com/alltuner/factoryfloor/commit/c0b998c81827e0321f1cff9dc3e5e8e2ee03eb45))
* increase DMG window height so skyline is visible ([#238](https://github.com/alltuner/factoryfloor/issues/238)) ([79e9a32](https://github.com/alltuner/factoryfloor/commit/79e9a32919973d639418d06a71929a0e83f2c360)), closes [#230](https://github.com/alltuner/factoryfloor/issues/230)
* resolve compiler warnings in Launcher, BrowserView, and Updater ([#241](https://github.com/alltuner/factoryfloor/issues/241)) ([645ea15](https://github.com/alltuner/factoryfloor/commit/645ea15efdfd3e7a6424eff7a958fa2e5ebb04af)), closes [#228](https://github.com/alltuner/factoryfloor/issues/228)
* trigger Sparkle update from sidebar instead of opening website ([#237](https://github.com/alltuner/factoryfloor/issues/237)) ([5b74416](https://github.com/alltuner/factoryfloor/commit/5b7441650749205026c9316c49f2f03db976f4c8)), closes [#232](https://github.com/alltuner/factoryfloor/issues/232)
* use interactive login shell (-lic) for tool version manager support ([#243](https://github.com/alltuner/factoryfloor/issues/243)) ([d48ee31](https://github.com/alltuner/factoryfloor/commit/d48ee3131ca760cfe2876bddb2c4a8ec2b2370b1))

## [0.1.49](https://github.com/alltuner/factoryfloor/compare/v0.1.48...v0.1.49) (2026-03-30)


### Features

* add launch at login toggle in Settings ([#227](https://github.com/alltuner/factoryfloor/issues/227)) ([6c5dd43](https://github.com/alltuner/factoryfloor/commit/6c5dd43e957001e675a9ba4ebb5fa92ab1744baa)), closes [#224](https://github.com/alltuner/factoryfloor/issues/224)
* direct DMG download and styled installer ([#225](https://github.com/alltuner/factoryfloor/issues/225)) ([8fbafdf](https://github.com/alltuner/factoryfloor/commit/8fbafdfd7d1fc3dc0fa3c45de8d943b17d95b3cb))


### Bug Fixes

* disable update checker in debug builds ([#209](https://github.com/alltuner/factoryfloor/issues/209)) ([ddb0e54](https://github.com/alltuner/factoryfloor/commit/ddb0e54414eaf84e82af172e5758025843af75a4))
* match WKUIDelegate completion handler signatures for concurrency ([#212](https://github.com/alltuner/factoryfloor/issues/212)) ([9d807a5](https://github.com/alltuner/factoryfloor/commit/9d807a5213049db058ca715c3d0b2c961a4d1944))
* read Sparkle changelog from CHANGELOG.md instead of GitHub release ([#221](https://github.com/alltuner/factoryfloor/issues/221)) ([087afee](https://github.com/alltuner/factoryfloor/commit/087afee420dd88c7028870e5a571c8a19066b511))
* resolve LSP false positives for conditionally compiled AppConstants ([#213](https://github.com/alltuner/factoryfloor/issues/213)) ([a105cf6](https://github.com/alltuner/factoryfloor/commit/a105cf6964f123743a9b0abf6b2bf5e463c86763)), closes [#211](https://github.com/alltuner/factoryfloor/issues/211)
* run worktree build in background to speed up creation ([#214](https://github.com/alltuner/factoryfloor/issues/214)) ([a2ed834](https://github.com/alltuner/factoryfloor/commit/a2ed83426974ec7a962e59a0e29d6e1c9c0adf5b))
* **website:** prevent horizontal scroll on mobile Safari ([#218](https://github.com/alltuner/factoryfloor/issues/218)) ([8e68359](https://github.com/alltuner/factoryfloor/commit/8e683590c89c5498222c72dd761b901a9c7934f0))


### Refactoring

* remove ScriptLogger and move logging toggle to privacy section ([#216](https://github.com/alltuner/factoryfloor/issues/216)) ([3858229](https://github.com/alltuner/factoryfloor/commit/385822910afd9ab3d9ac6b549938d0a6cb144932))


### Miscellaneous

* add __pycache__ to .gitignore ([#223](https://github.com/alltuner/factoryfloor/issues/223)) ([015d9ec](https://github.com/alltuner/factoryfloor/commit/015d9ec53554bceead26d10f4973e5891acea72a)), closes [#222](https://github.com/alltuner/factoryfloor/issues/222)


### Documentation

* add terminal resilience design doc ([#219](https://github.com/alltuner/factoryfloor/issues/219)) ([06ab89a](https://github.com/alltuner/factoryfloor/commit/06ab89ad0ba0a14f6250ea77e1e6a6246da4da1d))
* add terminal spawning architecture reference ([#217](https://github.com/alltuner/factoryfloor/issues/217)) ([77b11c3](https://github.com/alltuner/factoryfloor/commit/77b11c3c21ae58dc7f592ffa20b651f0d1282c5c))

## [0.1.48](https://github.com/alltuner/factoryfloor/compare/v0.1.47...v0.1.48) (2026-03-29)


### Features

* show changelog in Sparkle update window ([#206](https://github.com/alltuner/factoryfloor/issues/206)) ([e32562c](https://github.com/alltuner/factoryfloor/commit/e32562cb719a3a3c674687e47cca89d6fe5bfd90))


### Bug Fixes

* close button on workspace tabs not intercepting clicks ([#208](https://github.com/alltuner/factoryfloor/issues/208)) ([e51bd82](https://github.com/alltuner/factoryfloor/commit/e51bd8233334eb07b0a37fb06dbd1f751683f424))
* close button on workspace tabs not working ([#203](https://github.com/alltuner/factoryfloor/issues/203)) ([571dab4](https://github.com/alltuner/factoryfloor/commit/571dab4ded1d133ef66d262d1537c6e44636a744))
* create logs directory before revealing in Finder ([#201](https://github.com/alltuner/factoryfloor/issues/201)) ([86b8344](https://github.com/alltuner/factoryfloor/commit/86b83444ad8cfa52e93f23d6233feaca0b3208fc))
* hide add-workstream button for non-git projects ([#204](https://github.com/alltuner/factoryfloor/issues/204)) ([af30344](https://github.com/alltuner/factoryfloor/commit/af30344d62018e5015936a92576a799d6f67134d))
* inject login shell PATH into terminal environment ([#205](https://github.com/alltuner/factoryfloor/issues/205)) ([2aa33aa](https://github.com/alltuner/factoryfloor/commit/2aa33aa111cfafaa42938f8da6009d9971b968ac))


### Miscellaneous

* **deps:** update astral-sh/setup-uv action to v7 ([#207](https://github.com/alltuner/factoryfloor/issues/207)) ([8b2cfda](https://github.com/alltuner/factoryfloor/commit/8b2cfda4bbfe0afdbcb6f3965e56e0c9de4608eb))

## [0.1.47](https://github.com/alltuner/factoryfloor/compare/v0.1.46...v0.1.47) (2026-03-29)


### Features

* add file-based logging for setup, run, and teardown scripts ([#198](https://github.com/alltuner/factoryfloor/issues/198)) ([949cf67](https://github.com/alltuner/factoryfloor/commit/949cf674bf60aba5b57d01bddf667ef39bd0ef64))
* show changelog in Sparkle update window ([#200](https://github.com/alltuner/factoryfloor/issues/200)) ([3daf92a](https://github.com/alltuner/factoryfloor/commit/3daf92af357e5f69ed804a5f9c388019e21b231b))


### Bug Fixes

* discover CLI tools from user's login shell PATH ([#196](https://github.com/alltuner/factoryfloor/issues/196)) ([b00ae30](https://github.com/alltuner/factoryfloor/commit/b00ae30edefa0939a67767ec039537ebc3fc4ce1))
* suppress incomplete umbrella header warnings from GhosttyKit ([#199](https://github.com/alltuner/factoryfloor/issues/199)) ([9f4ad38](https://github.com/alltuner/factoryfloor/commit/9f4ad38c9e05b842898a8b8bb744c5d9af795336))

## [0.1.46](https://github.com/alltuner/factoryfloor/compare/v0.1.45...v0.1.46) (2026-03-27)


### Bug Fixes

* handle Claude Code versions without --name flag ([#191](https://github.com/alltuner/factoryfloor/issues/191)) ([18d805b](https://github.com/alltuner/factoryfloor/commit/18d805ba3c6b6aaec023b35ac91eb3ae01823f48))


### Miscellaneous

* **deps:** update actions/deploy-pages action to v5 ([#187](https://github.com/alltuner/factoryfloor/issues/187)) ([82fa566](https://github.com/alltuner/factoryfloor/commit/82fa566265dcaa9bb4b21d742f1a58162e46b2fc))

## [0.1.45](https://github.com/alltuner/factoryfloor/compare/v0.1.44...v0.1.45) (2026-03-25)


### Features

* add anonymous usage telemetry via self-hosted Umami ([#186](https://github.com/alltuner/factoryfloor/issues/186)) ([392848c](https://github.com/alltuner/factoryfloor/commit/392848cfa8da966016f01bf7cc502f08ef59671f))
* **website:** embed YouTube demo video in hero section ([#185](https://github.com/alltuner/factoryfloor/issues/185)) ([fb94c51](https://github.com/alltuner/factoryfloor/commit/fb94c511f49dd09fdf1b7e3c25a80b347c1bfada))


### Bug Fixes

* **browser:** handle JavaScript alert, confirm, and prompt dialogs ([#184](https://github.com/alltuner/factoryfloor/issues/184)) ([e4e40bf](https://github.com/alltuner/factoryfloor/commit/e4e40bfaad9ab6347de3dac5050e7b188158ec68))
* cache WKWebView instances to prevent browser tab reload on switch ([#183](https://github.com/alltuner/factoryfloor/issues/183)) ([b6bd587](https://github.com/alltuner/factoryfloor/commit/b6bd587cdb252eb849209af8e9e844449548137a))


### Documentation

* awesome lists submission guide and README install improvements ([#179](https://github.com/alltuner/factoryfloor/issues/179)) ([ae855a1](https://github.com/alltuner/factoryfloor/commit/ae855a1d0c8314aeb10f5039b9672ef0615e7c31))
* replace CLI-centric Get Started with in-app workflow ([#181](https://github.com/alltuner/factoryfloor/issues/181)) ([dd6347d](https://github.com/alltuner/factoryfloor/commit/dd6347d48a125f0d391e8a1d9272c93b26fff327))
* update awesome lists tracking table with submission status ([#182](https://github.com/alltuner/factoryfloor/issues/182)) ([a91bee1](https://github.com/alltuner/factoryfloor/commit/a91bee19e6900cd572bc5da698d454c47908feff))

## [0.1.44](https://github.com/alltuner/factoryfloor/compare/v0.1.43...v0.1.44) (2026-03-24)


### Bug Fixes

* split ProjectSidebar body into computed properties to fix type-check timeout ([#177](https://github.com/alltuner/factoryfloor/issues/177)) ([a48545c](https://github.com/alltuner/factoryfloor/commit/a48545cb22dc02eb6a585b4efb422d8585ca2f10))

## [0.1.43](https://github.com/alltuner/factoryfloor/compare/v0.1.42...v0.1.43) (2026-03-24)


### Bug Fixes

* break up complex ProjectSidebar body to fix release build failure ([#175](https://github.com/alltuner/factoryfloor/issues/175)) ([c49002a](https://github.com/alltuner/factoryfloor/commit/c49002a15646bebb7306db175a5fd0cdf25989c5))

## [0.1.42](https://github.com/alltuner/factoryfloor/compare/v0.1.41...v0.1.42) (2026-03-24)


### Features

* localize NS*UsageDescription privacy strings via InfoPlist.strings ([#173](https://github.com/alltuner/factoryfloor/issues/173)) ([98d4358](https://github.com/alltuner/factoryfloor/commit/98d4358733484b8be59a7a001aa73ce0b206438d)), closes [#172](https://github.com/alltuner/factoryfloor/issues/172)


### Bug Fixes

* add privacy entitlements and TCC usage descriptions for embedded terminal ([#171](https://github.com/alltuner/factoryfloor/issues/171)) ([87c4216](https://github.com/alltuner/factoryfloor/commit/87c4216482fe07fe5c4797ab6ddf4829b8c0995f)), closes [#167](https://github.com/alltuner/factoryfloor/issues/167)
* preserve terminal and browser tabs across workspace navigation ([#168](https://github.com/alltuner/factoryfloor/issues/168)) ([be89532](https://github.com/alltuner/factoryfloor/commit/be89532f3fec4c23715bca40715306c665d5543d))
* sidebar archive button fails due to stale workstream index cache ([#170](https://github.com/alltuner/factoryfloor/issues/170)) ([3727c40](https://github.com/alltuner/factoryfloor/commit/3727c40af9e3db31ce27018abec071ab382337f7))
* use login shell for agent and tmux commands to load user PATH ([#174](https://github.com/alltuner/factoryfloor/issues/174)) ([debcaad](https://github.com/alltuner/factoryfloor/commit/debcaad4bb195ff070fcab0507839592c9826459))

## [0.1.41](https://github.com/alltuner/factoryfloor/compare/v0.1.40...v0.1.41) (2026-03-23)


### Bug Fixes

* rewrite ff-run to exec command directly for ghostty PTY compatibility ([#166](https://github.com/alltuner/factoryfloor/issues/166)) ([90871a9](https://github.com/alltuner/factoryfloor/commit/90871a9f87772ba24ad5400cd8a40e2e74cc9981))
* run build in worktree-create hook for SourceKit resolution ([#163](https://github.com/alltuner/factoryfloor/issues/163)) ([1184e7b](https://github.com/alltuner/factoryfloor/commit/1184e7bd3070ec75df62db098ee4fdc436e7092d)), closes [#161](https://github.com/alltuner/factoryfloor/issues/161)
* skip symlinks when loading doc files in info panel ([#160](https://github.com/alltuner/factoryfloor/issues/160)) ([cd97a42](https://github.com/alltuner/factoryfloor/commit/cd97a42ec950d66da2bc04b5414d4b13d4286e23))
* **website:** link changelog versions to GitHub releases instead of diffs ([#164](https://github.com/alltuner/factoryfloor/issues/164)) ([7f0ccd9](https://github.com/alltuner/factoryfloor/commit/7f0ccd99922f3973943ff18a4ab2c0fa57350a1f))


### CI/CD

* make Ghostty compat test manual-only and arm64-only ([#165](https://github.com/alltuner/factoryfloor/issues/165)) ([2e56331](https://github.com/alltuner/factoryfloor/commit/2e56331d3d5648969a5ce0b8794016f4a76d78a1))

## [0.1.40](https://github.com/alltuner/factoryfloor/compare/v0.1.39...v0.1.40) (2026-03-19)


### Features

* **website:** add llms.txt for AI crawler discovery ([#156](https://github.com/alltuner/factoryfloor/issues/156)) ([1e4fcc2](https://github.com/alltuner/factoryfloor/commit/1e4fcc2d7fb9c3c2f13eaefd113ce0460c7d000e))


### Bug Fixes

* use heap-allocated C strings for ghostty env vars ([#159](https://github.com/alltuner/factoryfloor/issues/159)) ([3c66311](https://github.com/alltuner/factoryfloor/commit/3c6631153e95322e78baa490f5618564fb7889bc))


### Performance

* share SPM package cache across worktrees ([#158](https://github.com/alltuner/factoryfloor/issues/158)) ([e531a5a](https://github.com/alltuner/factoryfloor/commit/e531a5a5aeb5f66db72b8c29141d00d5b4ed80bb))

## [0.1.39](https://github.com/alltuner/factoryfloor/compare/v0.1.38...v0.1.39) (2026-03-19)


### CI/CD

* fix build warnings and improve CI caching ([#154](https://github.com/alltuner/factoryfloor/issues/154)) ([1c2db0b](https://github.com/alltuner/factoryfloor/commit/1c2db0b6d18e5c059aa72b14e705e4df6f88297c))

## [0.1.38](https://github.com/alltuner/factoryfloor/compare/v0.1.37...v0.1.38) (2026-03-19)


### Bug Fixes

* **ci:** prevent premature website deploy during releases ([#145](https://github.com/alltuner/factoryfloor/issues/145)) ([dd2967c](https://github.com/alltuner/factoryfloor/commit/dd2967c4a3b87a0eb225eaf1ae4797c95761e732))
* host appcast on website to avoid Sparkle update race condition ([#149](https://github.com/alltuner/factoryfloor/issues/149)) ([5984c50](https://github.com/alltuner/factoryfloor/commit/5984c5012a7632df4d59e55bad03309cd5070d5a))
* replace blocking runModal calls with async alternatives ([#148](https://github.com/alltuner/factoryfloor/issues/148)) ([a0d7e73](https://github.com/alltuner/factoryfloor/commit/a0d7e734bcf22de1f4a1d81ffc71b16d0457639d))


### Refactoring

* **ci:** embed Sparkle public key in project.yml ([#147](https://github.com/alltuner/factoryfloor/issues/147)) ([6465fb7](https://github.com/alltuner/factoryfloor/commit/6465fb7258e490a1f663432f8938e3b0c3c82278))
* **ci:** embed Sparkle public key in project.yml ([#147](https://github.com/alltuner/factoryfloor/issues/147)) ([f7870fa](https://github.com/alltuner/factoryfloor/commit/f7870fabe94d26be60d52bcb054822743fefbe86))

## [0.1.37](https://github.com/alltuner/factoryfloor/compare/v0.1.36...v0.1.37) (2026-03-19)


### Bug Fixes

* wrap preloaded setup script in login shell ([#143](https://github.com/alltuner/factoryfloor/issues/143)) ([a263d35](https://github.com/alltuner/factoryfloor/commit/a263d35f94a7befdaa19e6922bd88b57ddb5e2a7))

## [0.1.36](https://github.com/alltuner/factoryfloor/compare/v0.1.35...v0.1.36) (2026-03-19)


### Refactoring

* generate Info.plist via XcodeGen and versions.json at deploy time ([#141](https://github.com/alltuner/factoryfloor/issues/141)) ([c1d624b](https://github.com/alltuner/factoryfloor/commit/c1d624b9f5f3192b20213917bdfd33b8c936a153))


### Miscellaneous

* update versions.json to v0.1.35 ([4e0a3ac](https://github.com/alltuner/factoryfloor/commit/4e0a3ac0b8411d4380660ebcce7564ef243df083))

## [0.1.35](https://github.com/alltuner/factoryfloor/compare/v0.1.34...v0.1.35) (2026-03-19)


### Bug Fixes

* correct TmuxSessionTests assertions to match actual output ([#138](https://github.com/alltuner/factoryfloor/issues/138)) ([76dbb87](https://github.com/alltuner/factoryfloor/commit/76dbb87cae1e2dbb6360dbebf35cf810324a8dae)), closes [#137](https://github.com/alltuner/factoryfloor/issues/137)


### Miscellaneous

* update versions.json to v0.1.34 ([4b58179](https://github.com/alltuner/factoryfloor/commit/4b58179dae5c2343039dbe2cc1a907d76df78cdc))

## [0.1.34](https://github.com/alltuner/factoryfloor/compare/v0.1.33...v0.1.34) (2026-03-19)


### Bug Fixes

* run setup/run/teardown scripts in user's login shell ([#135](https://github.com/alltuner/factoryfloor/issues/135)) ([b9d8340](https://github.com/alltuner/factoryfloor/commit/b9d8340a968ccd53859615d7087f869695dc3b2f))


### Miscellaneous

* update versions.json to v0.1.33 ([27ea914](https://github.com/alltuner/factoryfloor/commit/27ea91456cf15ec4d83429e8e0f8e0e15dceb745))

## [0.1.33](https://github.com/alltuner/factoryfloor/compare/v0.1.32...v0.1.33) (2026-03-19)


### Bug Fixes

* **ci:** make dSYM upload non-blocking for releases ([#133](https://github.com/alltuner/factoryfloor/issues/133)) ([e73b829](https://github.com/alltuner/factoryfloor/commit/e73b8299924c5b0a05b6ee0672d7cc2bd1a17a9e))

## [0.1.32](https://github.com/alltuner/factoryfloor/compare/v0.1.31...v0.1.32) (2026-03-19)


### Bug Fixes

* upload dSYMs to Sentry so crash reports are symbolicated ([#131](https://github.com/alltuner/factoryfloor/issues/131)) ([7f4f2b9](https://github.com/alltuner/factoryfloor/commit/7f4f2b9cc80efbd7e0e35b1d62da7b5a50aaf9ff))


### Miscellaneous

* update versions.json to v0.1.31 ([5b0cbbe](https://github.com/alltuner/factoryfloor/commit/5b0cbbea2197b50b8da6d5f020735c825d49a165))

## [0.1.31](https://github.com/alltuner/factoryfloor/compare/v0.1.30...v0.1.31) (2026-03-19)


### Bug Fixes

* align CFBundleVersion with semver so Sparkle detects updates ([#129](https://github.com/alltuner/factoryfloor/issues/129)) ([0bcb0aa](https://github.com/alltuner/factoryfloor/commit/0bcb0aa42c968725bb0efdc76b6f8c0b5b3bf9fd))


### Miscellaneous

* update versions.json to v0.1.30 ([a319936](https://github.com/alltuner/factoryfloor/commit/a31993680a3a5f5ed6abb9b8f2bd7064ccb2a696))

## [0.1.30](https://github.com/alltuner/factoryfloor/compare/v0.1.29...v0.1.30) (2026-03-19)


### Features

* display app version on welcome screen and centralize version access ([#125](https://github.com/alltuner/factoryfloor/issues/125)) ([85d8856](https://github.com/alltuner/factoryfloor/commit/85d8856429c013bd125e94131496b9045eb355c9))
* resolve git worktree paths to main repository when adding projects ([#127](https://github.com/alltuner/factoryfloor/issues/127)) ([780f26d](https://github.com/alltuner/factoryfloor/commit/780f26dafed1dc65aaf5fd4f95bca8ad79fb10fc))


### Miscellaneous

* update versions.json to v0.1.29 ([4649027](https://github.com/alltuner/factoryfloor/commit/4649027154a37bd29fd256193ad8170ddfd800ed))

## [0.1.29](https://github.com/alltuner/factoryfloor/compare/v0.1.28...v0.1.29) (2026-03-18)


### Features

* show port indicator in sidebar and title bar ([#119](https://github.com/alltuner/factoryfloor/issues/119)) ([#123](https://github.com/alltuner/factoryfloor/issues/123)) ([cdb1731](https://github.com/alltuner/factoryfloor/commit/cdb1731c8c7b00a231c081a637a314421e540ff4))


### Bug Fixes

* set run-state files to 0600 and directories to 0700 ([#97](https://github.com/alltuner/factoryfloor/issues/97)) ([#121](https://github.com/alltuner/factoryfloor/issues/121)) ([8009d0d](https://github.com/alltuner/factoryfloor/commit/8009d0db9fe1a479c6a2246450514e37ac3b80c4))
* show spinner when environment pane is restarting ([#89](https://github.com/alltuner/factoryfloor/issues/89)) ([#120](https://github.com/alltuner/factoryfloor/issues/120)) ([7bc3fc3](https://github.com/alltuner/factoryfloor/commit/7bc3fc398e506e88b09062f59a5ba2a810d5cffa))


### Refactoring

* remove legacy JSON file migration code ([#93](https://github.com/alltuner/factoryfloor/issues/93)) ([#122](https://github.com/alltuner/factoryfloor/issues/122)) ([3b5041c](https://github.com/alltuner/factoryfloor/commit/3b5041ca4f6bca93aa09ef722c3544be1904298d))


### Miscellaneous

* update versions.json to v0.1.28 ([1507e37](https://github.com/alltuner/factoryfloor/commit/1507e37d77a4e65753793b8e23abe2215a90bddc))

## [0.1.28](https://github.com/alltuner/factoryfloor/compare/v0.1.27...v0.1.28) (2026-03-18)


### Bug Fixes

* don't double-escape tmux command argument ([#115](https://github.com/alltuner/factoryfloor/issues/115)) ([91aad5e](https://github.com/alltuner/factoryfloor/commit/91aad5eca06148d9739f41438fd5ea19e0ab77a5))


### Miscellaneous

* update versions.json to v0.1.27 ([2daee40](https://github.com/alltuner/factoryfloor/commit/2daee401eed245da006fe552f3ce64b8eecb7842))

## [0.1.27](https://github.com/alltuner/factoryfloor/compare/v0.1.26...v0.1.27) (2026-03-18)


### Bug Fixes

* flatten tmux command to single sh -c level, eliminate nested escaping ([#114](https://github.com/alltuner/factoryfloor/issues/114)) ([c42631f](https://github.com/alltuner/factoryfloor/commit/c42631f113abf10e71498088391b011705b1cbb6))


### Miscellaneous

* update versions.json to v0.1.26 ([0776e67](https://github.com/alltuner/factoryfloor/commit/0776e678857a34597729058bd7b25a49ffced837))


### Documentation

* add hybrid adoption strategy to SwiftGitX analysis ([#112](https://github.com/alltuner/factoryfloor/issues/112)) ([668b3cd](https://github.com/alltuner/factoryfloor/commit/668b3cdae7502609409d795ec692474d85460312))
* add SwiftGitX feasibility analysis ([#110](https://github.com/alltuner/factoryfloor/issues/110)) ([2970473](https://github.com/alltuner/factoryfloor/commit/297047352b56e656ae618829dcfb2463ea3add61))

## [0.1.26](https://github.com/alltuner/factoryfloor/compare/v0.1.25...v0.1.26) (2026-03-18)


### Bug Fixes

* **ci:** add --options=runtime to framework re-signing step ([#108](https://github.com/alltuner/factoryfloor/issues/108)) ([5dcb866](https://github.com/alltuner/factoryfloor/commit/5dcb8668426582d6d0c6bc19d085daafc3666dd5))

## [0.1.25](https://github.com/alltuner/factoryfloor/compare/v0.1.24...v0.1.25) (2026-03-18)


### Bug Fixes

* remove stale baseDirectory argument from MarkdownContentView call ([#106](https://github.com/alltuner/factoryfloor/issues/106)) ([1758aba](https://github.com/alltuner/factoryfloor/commit/1758aba868bd81b884a445f59162f641b0db3e2e))

## [0.1.24](https://github.com/alltuner/factoryfloor/compare/v0.1.23...v0.1.24) (2026-03-18)


### Features

* add Sparkle auto-update ([#39](https://github.com/alltuner/factoryfloor/issues/39)) ([#80](https://github.com/alltuner/factoryfloor/issues/80)) ([83acde7](https://github.com/alltuner/factoryfloor/commit/83acde778dce1d4963c1f06c7f83087ba303ecb1))
* **website:** mobile screenshot layout and modal viewer ([#74](https://github.com/alltuner/factoryfloor/issues/74)) ([#78](https://github.com/alltuner/factoryfloor/issues/78)) ([7cf81e5](https://github.com/alltuner/factoryfloor/commit/7cf81e55ed7729cf7aa9f707861f75b5fda547cb))


### Bug Fixes

* async worktree creation with loading spinner ([#92](https://github.com/alltuner/factoryfloor/issues/92), [#87](https://github.com/alltuner/factoryfloor/issues/87)) ([#101](https://github.com/alltuner/factoryfloor/issues/101)) ([a0d8580](https://github.com/alltuner/factoryfloor/commit/a0d858063b742cb2721dfcbefb3f54d7c66842f1))
* double-quote tmux -e values to handle spaces and special chars ([#94](https://github.com/alltuner/factoryfloor/issues/94)) ([#104](https://github.com/alltuner/factoryfloor/issues/104)) ([a31a676](https://github.com/alltuner/factoryfloor/commit/a31a67668552fa27eba169f3c88a216c466d7b88))
* localize all user-facing strings in alerts and prune UI ([#88](https://github.com/alltuner/factoryfloor/issues/88)) ([#103](https://github.com/alltuner/factoryfloor/issues/103)) ([4fabdb0](https://github.com/alltuner/factoryfloor/commit/4fabdb0c913eb9d6a31f9e1383cd6a6c12cde95c))
* require user consent for factoryfloor:// URL scheme ([#98](https://github.com/alltuner/factoryfloor/issues/98)) ([#102](https://github.com/alltuner/factoryfloor/issues/102)) ([cfb2e77](https://github.com/alltuner/factoryfloor/commit/cfb2e775d3bdb3385af633317c6876aa7d6adb92))
* strip raw HTML from markdown rendering, remove file:// base URL ([#95](https://github.com/alltuner/factoryfloor/issues/95)) ([#99](https://github.com/alltuner/factoryfloor/issues/99)) ([5c4dce5](https://github.com/alltuner/factoryfloor/commit/5c4dce584ddaddcd8ef0a58e04f0d8ab6e946b1b))


### Refactoring

* move run-state and tmux.conf to ~/Library/Caches/factoryfloor/ ([#75](https://github.com/alltuner/factoryfloor/issues/75)) ([#76](https://github.com/alltuner/factoryfloor/issues/76)) ([a1de232](https://github.com/alltuner/factoryfloor/commit/a1de232cf57d9eb2754ebcf9c29a1abb05e3149a))


### Miscellaneous

* add prek pre-commit hooks ([#82](https://github.com/alltuner/factoryfloor/issues/82)) ([#83](https://github.com/alltuner/factoryfloor/issues/83)) ([19f08f3](https://github.com/alltuner/factoryfloor/commit/19f08f3218f56b875e0734a53b53a51c735c8637))
* add SwiftFormat hook and update AGENTS.md ([#84](https://github.com/alltuner/factoryfloor/issues/84), [#85](https://github.com/alltuner/factoryfloor/issues/85)) ([#86](https://github.com/alltuner/factoryfloor/issues/86)) ([8656ea8](https://github.com/alltuner/factoryfloor/commit/8656ea81659f318906874885a011c83cb7055841))
* update versions.json to v0.1.23 ([1f0ef5d](https://github.com/alltuner/factoryfloor/commit/1f0ef5d489abaa737bbd1255db2aedb84dce33be))


### Documentation

* add SwiftGit2 feasibility analysis (recommendation: don't adopt) ([#105](https://github.com/alltuner/factoryfloor/issues/105)) ([38fce35](https://github.com/alltuner/factoryfloor/commit/38fce358fc98c59d66e401726e6b2dc69348d47c))
* document ProjectList ObservableObject audit results ([#91](https://github.com/alltuner/factoryfloor/issues/91)) ([#100](https://github.com/alltuner/factoryfloor/issues/100)) ([b38e2b7](https://github.com/alltuner/factoryfloor/commit/b38e2b77b55f42f33822ce4be24f1c84d9a9b70d))

## [0.1.23](https://github.com/alltuner/factoryfloor/compare/v0.1.22...v0.1.23) (2026-03-18)


### Bug Fixes

* migrate project storage from JSON files to UserDefaults ([#70](https://github.com/alltuner/factoryfloor/issues/70)) ([9a86fa5](https://github.com/alltuner/factoryfloor/commit/9a86fa5c14adacbfdaf111b58f31663a27924a59)), closes [#46](https://github.com/alltuner/factoryfloor/issues/46)
* migrate project storage from JSON files to UserDefaults ([#72](https://github.com/alltuner/factoryfloor/issues/72)) ([4a88ebe](https://github.com/alltuner/factoryfloor/commit/4a88ebe497b782bbd02ad4ffd6f1a4195f3f9551)), closes [#46](https://github.com/alltuner/factoryfloor/issues/46)


### Miscellaneous

* update versions.json to v0.1.22 ([51075bb](https://github.com/alltuner/factoryfloor/commit/51075bb96d8fb9430239461201d092385e4e4de5))


### Documentation

* add Sparkle scoping doc; fix(website): native changelog rendering ([#41](https://github.com/alltuner/factoryfloor/issues/41)) ([#73](https://github.com/alltuner/factoryfloor/issues/73)) ([ee9805b](https://github.com/alltuner/factoryfloor/commit/ee9805b6ba1d6400d5ddf45bf76748bcccf5421c))

## [0.1.22](https://github.com/alltuner/factoryfloor/compare/v0.1.21...v0.1.22) (2026-03-18)


### Bug Fixes

* remove double shell-escaping of tmux -e env flags ([#64](https://github.com/alltuner/factoryfloor/issues/64)) ([be08aa4](https://github.com/alltuner/factoryfloor/commit/be08aa45420f6b380dfce87298f866cb47060258))


### Miscellaneous

* update versions.json to v0.1.21 ([db0a820](https://github.com/alltuner/factoryfloor/commit/db0a820ee71fa496a9999e63b851079556862769))

## [0.1.21](https://github.com/alltuner/factoryfloor/compare/v0.1.20...v0.1.21) (2026-03-18)


### Bug Fixes

* **ci:** match local and CI build environments ([#59](https://github.com/alltuner/factoryfloor/issues/59)), add SPM cache path ([#38](https://github.com/alltuner/factoryfloor/issues/38)) ([#60](https://github.com/alltuner/factoryfloor/issues/60)) ([771dc21](https://github.com/alltuner/factoryfloor/commit/771dc2117f98cc16b0b60ea78c232418c1ad7863))
* use ObservableObject for projects to fix Release @State timing ([#43](https://github.com/alltuner/factoryfloor/issues/43)) ([#63](https://github.com/alltuner/factoryfloor/issues/63)) ([c0568c8](https://github.com/alltuner/factoryfloor/commit/c0568c84ccccd8da0761b79b8347921326e4940d))


### Miscellaneous

* update versions.json to v0.1.20 ([88939d1](https://github.com/alltuner/factoryfloor/commit/88939d16b69dd24981be021ea4fc8de3bca76052))


### Documentation

* add release command to build instructions ([#62](https://github.com/alltuner/factoryfloor/issues/62)) ([4ed8099](https://github.com/alltuner/factoryfloor/commit/4ed80997b166a35a9ba80262c2c4b38dc37715d7))

## [0.1.20](https://github.com/alltuner/factoryfloor/compare/v0.1.19...v0.1.20) (2026-03-18)


### Bug Fixes

* use notifications for project/workstream creation ([#43](https://github.com/alltuner/factoryfloor/issues/43)) ([#57](https://github.com/alltuner/factoryfloor/issues/57)) ([75ed058](https://github.com/alltuner/factoryfloor/commit/75ed058599bf263a43af98b5750f9457a1e21f5a))


### Miscellaneous

* update versions.json to v0.1.19 ([0aed24f](https://github.com/alltuner/factoryfloor/commit/0aed24f1b5ff5a656f803d819cdf22b35f988cf8))

## [0.1.19](https://github.com/alltuner/factoryfloor/compare/v0.1.18...v0.1.19) (2026-03-18)


### Bug Fixes

* delay selection after projects mutation to ensure SwiftUI commits ([#43](https://github.com/alltuner/factoryfloor/issues/43)) ([#55](https://github.com/alltuner/factoryfloor/issues/55)) ([ef451ff](https://github.com/alltuner/factoryfloor/commit/ef451ff0536d632744185b48e7b91657f9418714))


### Miscellaneous

* update versions.json to v0.1.18 ([5297fc7](https://github.com/alltuner/factoryfloor/commit/5297fc7a83ef28c566f86a84c898415bfa387899))

## [0.1.18](https://github.com/alltuner/factoryfloor/compare/v0.1.17...v0.1.18) (2026-03-18)


### Bug Fixes

* use atomic callbacks for project and workstream creation ([#43](https://github.com/alltuner/factoryfloor/issues/43)) ([#53](https://github.com/alltuner/factoryfloor/issues/53)) ([080bcb2](https://github.com/alltuner/factoryfloor/commit/080bcb2b9612934b6328aa7432e04d4d32e845c2))


### Miscellaneous

* update versions.json to v0.1.17 ([65042c2](https://github.com/alltuner/factoryfloor/commit/65042c20894d7c95ef70519009ab287f785a4556))

## [0.1.17](https://github.com/alltuner/factoryfloor/compare/v0.1.16...v0.1.17) (2026-03-18)


### Bug Fixes

* **ci:** add actions:write permission for website deploy trigger ([#50](https://github.com/alltuner/factoryfloor/issues/50)) ([272903b](https://github.com/alltuner/factoryfloor/commit/272903b156793a96a8182143fe77adaa6ebef1d9))
* defer workstream selection to let @Binding propagate ([#43](https://github.com/alltuner/factoryfloor/issues/43)) ([#52](https://github.com/alltuner/factoryfloor/issues/52)) ([d687430](https://github.com/alltuner/factoryfloor/commit/d687430d81728eb84fcd2ba224cf2f665ac0721b))


### Miscellaneous

* update versions.json to v0.1.16 ([ff602af](https://github.com/alltuner/factoryfloor/commit/ff602af9f8b7c59e551478d25382429b9e25eed4))

## [0.1.16](https://github.com/alltuner/factoryfloor/compare/v0.1.15...v0.1.16) (2026-03-17)


### Bug Fixes

* use os_log Logger with public privacy for debug logging ([#43](https://github.com/alltuner/factoryfloor/issues/43)) ([#49](https://github.com/alltuner/factoryfloor/issues/49)) ([467d749](https://github.com/alltuner/factoryfloor/commit/467d74982622974bccfe8332e2d8a9b1f96d3859))
* **website:** add brew update to upgrade instructions, trigger deploy after release ([#47](https://github.com/alltuner/factoryfloor/issues/47)) ([385f085](https://github.com/alltuner/factoryfloor/commit/385f085d5f96a711e3feabb456dffbafaa0f088a)), closes [#40](https://github.com/alltuner/factoryfloor/issues/40) [#42](https://github.com/alltuner/factoryfloor/issues/42)


### Miscellaneous

* update versions.json to v0.1.15 ([e898537](https://github.com/alltuner/factoryfloor/commit/e898537e0c959c4f36edb346df47e480cc5f4c05))

## [0.1.15](https://github.com/alltuner/factoryfloor/compare/v0.1.14...v0.1.15) (2026-03-17)


### Bug Fixes

* add comprehensive debug logging for workspace creation ([#43](https://github.com/alltuner/factoryfloor/issues/43)) ([#44](https://github.com/alltuner/factoryfloor/issues/44)) ([9e52aa1](https://github.com/alltuner/factoryfloor/commit/9e52aa1665b7f1da5c7c8a86a2ef091f5df8d749))


### Miscellaneous

* update versions.json to v0.1.14 ([b4c06bc](https://github.com/alltuner/factoryfloor/commit/b4c06bc849f1451a0a5507197d128c1f375ae16a))

## [0.1.14](https://github.com/alltuner/factoryfloor/compare/v0.1.13...v0.1.14) (2026-03-17)


### Bug Fixes

* **ci:** use correct xcodegen-action version tag (1.2.4, no v prefix) ([#36](https://github.com/alltuner/factoryfloor/issues/36)) ([70e79a6](https://github.com/alltuner/factoryfloor/commit/70e79a624e090429cb2e1e97a35ff67421dd76ed))

## [0.1.13](https://github.com/alltuner/factoryfloor/compare/v0.1.12...v0.1.13) (2026-03-17)


### Bug Fixes

* **ci:** use correct xcodegen action (xavierLowmiller/xcodegen-action) ([#34](https://github.com/alltuner/factoryfloor/issues/34)) ([abfcac3](https://github.com/alltuner/factoryfloor/commit/abfcac320332011b7cd50421a2b02e35fc53928c))

## [0.1.12](https://github.com/alltuner/factoryfloor/compare/v0.1.11...v0.1.12) (2026-03-17)


### Bug Fixes

* **ci:** correct xcodegen setup action name ([#32](https://github.com/alltuner/factoryfloor/issues/32)) ([a70ef8a](https://github.com/alltuner/factoryfloor/commit/a70ef8a0af8672665c46a851870e36257ea6d9db))

## [0.1.11](https://github.com/alltuner/factoryfloor/compare/v0.1.10...v0.1.11) (2026-03-17)


### Performance

* **ci:** replace brew with dedicated setup actions for zig and xcodegen ([#30](https://github.com/alltuner/factoryfloor/issues/30)) ([d438aaf](https://github.com/alltuner/factoryfloor/commit/d438aafae5a83a6b5f74c917abe08781f982e3ea))

## [0.1.10](https://github.com/alltuner/factoryfloor/compare/v0.1.9...v0.1.10) (2026-03-17)


### Performance

* **ci:** cache ghostty xcframework between builds ([#26](https://github.com/alltuner/factoryfloor/issues/26)) ([1d51987](https://github.com/alltuner/factoryfloor/commit/1d519873cecf52acf6ffee39c0d47ddd7f52b5a9))
* **ci:** cache SPM packages between builds ([#29](https://github.com/alltuner/factoryfloor/issues/29)) ([960b037](https://github.com/alltuner/factoryfloor/commit/960b03734755023fa4086987a4dfd15031f843a1))


### Miscellaneous

* **deps:** update actions/cache action to v5 ([#27](https://github.com/alltuner/factoryfloor/issues/27)) ([c506297](https://github.com/alltuner/factoryfloor/commit/c50629746d9936178b63399901f82dde0bbb14a2))

## [0.1.9](https://github.com/alltuner/factoryfloor/compare/v0.1.8...v0.1.9) (2026-03-17)


### Bug Fixes

* pass env vars to tmux sessions via -e flags ([#24](https://github.com/alltuner/factoryfloor/issues/24)) ([596f731](https://github.com/alltuner/factoryfloor/commit/596f7313c0a97dfb6ad092b3fb8ea2065d278681))

## [0.1.8](https://github.com/alltuner/factoryfloor/compare/v0.1.7...v0.1.8) (2026-03-17)


### Features

* **website:** add changelog page with timeline layout ([#20](https://github.com/alltuner/factoryfloor/issues/20)) ([d0b38e5](https://github.com/alltuner/factoryfloor/commit/d0b38e50c5043a5da22c8525b6145c5c1e1c1c9a))


### Bug Fixes

* **ci:** remove --deep from app re-signing, add debug logging ([#23](https://github.com/alltuner/factoryfloor/issues/23)) ([d298fb8](https://github.com/alltuner/factoryfloor/commit/d298fb898d6eb081daf244371c0a735208e175c3))
* let release-please bump version in Info.plist ([#22](https://github.com/alltuner/factoryfloor/issues/22)) ([1624a40](https://github.com/alltuner/factoryfloor/commit/1624a40be203c21b3723994b0fe1d3a2d4096fd4))


### Miscellaneous

* update versions.json to v0.1.7 ([7a67bf2](https://github.com/alltuner/factoryfloor/commit/7a67bf2ebb8cea5dc998e788a5c79e17e2f01687))

## [0.1.7](https://github.com/alltuner/factoryfloor/compare/v0.1.6...v0.1.7) (2026-03-17)


### Bug Fixes

* resolve workspace creation failure in production builds ([#18](https://github.com/alltuner/factoryfloor/issues/18)) ([ece00ab](https://github.com/alltuner/factoryfloor/commit/ece00ab0c20b17f4e169c16e1a748804a1ea8222))


### Miscellaneous

* update versions.json to v0.1.6 ([b0acea2](https://github.com/alltuner/factoryfloor/commit/b0acea2441e1fd2dc70ff7035b8b8afa12554fbc))

## [0.1.6](https://github.com/alltuner/factoryfloor/compare/v0.1.5...v0.1.6) (2026-03-17)


### Bug Fixes

* **ci:** enable hardened runtime and secure timestamps for notarization ([#16](https://github.com/alltuner/factoryfloor/issues/16)) ([5f52d57](https://github.com/alltuner/factoryfloor/commit/5f52d576c4ac87d1e88f6a002c291f9322fbafe7))

## [0.1.5](https://github.com/alltuner/factoryfloor/compare/v0.1.4...v0.1.5) (2026-03-17)


### Bug Fixes

* **ci:** fetch Apple notarization log on failure ([#14](https://github.com/alltuner/factoryfloor/issues/14)) ([7fc381e](https://github.com/alltuner/factoryfloor/commit/7fc381ee029486c13ac6e38248396683570c6087))

## [0.1.4](https://github.com/alltuner/factoryfloor/compare/v0.1.3...v0.1.4) (2026-03-17)


### Bug Fixes

* **ci:** skip ghostty app bundle build, only emit xcframework ([#12](https://github.com/alltuner/factoryfloor/issues/12)) ([c5844b3](https://github.com/alltuner/factoryfloor/commit/c5844b3b9203419281d0f61069b2dcb6307b1d9f))

## [0.1.3](https://github.com/alltuner/factoryfloor/compare/v0.1.2...v0.1.3) (2026-03-17)


### Bug Fixes

* **ci:** build ghostty xcframework before release build ([#10](https://github.com/alltuner/factoryfloor/issues/10)) ([f7be824](https://github.com/alltuner/factoryfloor/commit/f7be824119e04304c3a9c46ae84eadbb1f63489d))

## [0.1.2](https://github.com/alltuner/factoryfloor/compare/v0.1.1...v0.1.2) (2026-03-17)


### Bug Fixes

* resolve CI build failure and ff-run notarization ([#8](https://github.com/alltuner/factoryfloor/issues/8)) ([4e74409](https://github.com/alltuner/factoryfloor/commit/4e74409db010682053161d9f1c9bcffe263f1f3b))

## [0.1.1](https://github.com/alltuner/factoryfloor/compare/v0.1.0...v0.1.1) (2026-03-17)


### Features

* add accessibility labels to all interactive elements ([8fc8b9e](https://github.com/alltuner/factoryfloor/commit/8fc8b9e3bc99872af48ab12793082b300fb956b6))
* add copy-branch-name button in workstream info header ([017ea45](https://github.com/alltuner/factoryfloor/commit/017ea451e11b9ece5edb1582655de2d2d1415ba1))
* add doc tabs (README, CLAUDE, AGENTS) to project overview page ([41513e3](https://github.com/alltuner/factoryfloor/commit/41513e3ed1c8915f02acd40ea2f86595407d3138))
* add Environment tab with setup/run script terminals ([da14cfa](https://github.com/alltuner/factoryfloor/commit/da14cfafcb6e1dd2c5d56e965788bea276160490))
* add GitHub Sponsors and Buy Me a Coffee funding options ([3da86a5](https://github.com/alltuner/factoryfloor/commit/3da86a593d36ea92ea9c32e6c211b8181e6651a9))
* add keyboard shortcuts for Rebuild (⌃⇧S) and Start/Rerun (⌃⇧R) ([9d04703](https://github.com/alltuner/factoryfloor/commit/9d047035118f36bd3b435716ea1aa8460c161231))
* add onboarding view with prerequisites and getting started guide ([6b5b09c](https://github.com/alltuner/factoryfloor/commit/6b5b09c12c96dad7219617c557c21ffc673a6254))
* add run-script port detection ([360e453](https://github.com/alltuner/factoryfloor/commit/360e45343c411574bea435565b4027b957458655))
* add scripts/dev.sh for development workflow ([c0be015](https://github.com/alltuner/factoryfloor/commit/c0be0158d4f26c8971d3c642d08e5c4364d4da45))
* add Sentry crash reporting, update privacy policy ([5a2f954](https://github.com/alltuner/factoryfloor/commit/5a2f9547eafb1c6378eb037c54f6bd4a863aa464))
* add setting to disable quit confirmation ([9fb2579](https://github.com/alltuner/factoryfloor/commit/9fb25798b000d57b0bede1f7a591655b7aa8f80b))
* add sponsor message to ff CLI (~1 in 5 runs) ([2cf4428](https://github.com/alltuner/factoryfloor/commit/2cf442824e149e9a98da507f139aeb81524decc4))
* add update checker with sidebar notification badge ([21df890](https://github.com/alltuner/factoryfloor/commit/21df8907d26e08abcf020e8682c09fb5394ecd54))
* automate versions.json update in release workflow ([a5bfb02](https://github.com/alltuner/factoryfloor/commit/a5bfb02d799fc4578cd2f6f7a407b7de394e5a57))
* bundle ff CLI script in app resources ([c03257b](https://github.com/alltuner/factoryfloor/commit/c03257b12d06cd9e090a13184527e90ce1ec713e))
* change workstream navigation to Cmd+Shift+1-9 ([eae8d6a](https://github.com/alltuner/factoryfloor/commit/eae8d6a9d4018bab9206ad9726e1b70086c224c4))
* confirm before quit when workstreams are active ([ab43577](https://github.com/alltuner/factoryfloor/commit/ab435771d8f8c6cd7e48020614e125dab7d8fd1f))
* debug builds use separate identity from release ([23b0d22](https://github.com/alltuner/factoryfloor/commit/23b0d229c1db090af1f7397ba9d07889a76710d5))
* debug icon with orange band, tmux config in .config dir ([cd5d0e7](https://github.com/alltuner/factoryfloor/commit/cd5d0e7cf1e2421cd15bd202aae7ea2029369240))
* notify user when project directories are removed from disk ([e5e6238](https://github.com/alltuner/factoryfloor/commit/e5e6238ad3ea332062127ac6bf5961aa16fa670f))
* preload agent and environment terminals in background on workstream open ([ff8dd2e](https://github.com/alltuner/factoryfloor/commit/ff8dd2ec3598e1dc51adeba012a65a8567656bc7))
* replace MarkdownView with cmark-gfm WKWebView renderer ([3eb7380](https://github.com/alltuner/factoryfloor/commit/3eb7380d6fb2efcea5e8aed921162c7c95f98529))
* restore workspace tab state ([493facb](https://github.com/alltuner/factoryfloor/commit/493facb5ca593dc750b09c4a539615f6ce026ad6))
* separate URL scheme and CLI for debug builds ([ed97fc6](https://github.com/alltuner/factoryfloor/commit/ed97fc668e27371cd64fdf3d5e96b7b1a27a4b83))
* show "Run gh auth login" hint when gh is installed but not authenticated ([a224535](https://github.com/alltuner/factoryfloor/commit/a22453569301df6ceb9c60f9795f3f9f42f66030))
* show install prompt when Claude Code is not found ([49be786](https://github.com/alltuner/factoryfloor/commit/49be7865923e2b047ec9860ebcc90f311ab346ee))
* show page title in browser tab label ([f1f954d](https://github.com/alltuner/factoryfloor/commit/f1f954d65a907c8b3bbc83ce0fb6e12ba88a1dfb))
* show project icon in workstream info header if found ([5ad1966](https://github.com/alltuner/factoryfloor/commit/5ad19666c11ece9b74af9b6a16650904ef55ff71))
* show running command in terminal tab label ([895b6b6](https://github.com/alltuner/factoryfloor/commit/895b6b614971d1d056ea3010447af075a4ac2e20))
* **website:** add favicon, OG image, and SEO meta tags ([eb71e2a](https://github.com/alltuner/factoryfloor/commit/eb71e2ad16457ecd08787f5785d98dcb3c279f6f))
* **website:** add privacy policy page in 4 languages ([6c60735](https://github.com/alltuner/factoryfloor/commit/6c60735e9923a1643a42d6b173d1a8b5ed33a54d))
* **website:** add versions.json and /get page for update notifications ([0e9889d](https://github.com/alltuner/factoryfloor/commit/0e9889ded1a041915a3639527d13d55fbb285148))
* **website:** replace OG image with branded banner ([4c45058](https://github.com/alltuner/factoryfloor/commit/4c4505863760bb9ca277d1d545c4cbdc1ffa437c))
* **website:** replace terminal simulation with real app screenshots ([93cef2f](https://github.com/alltuner/factoryfloor/commit/93cef2f0bfa4a003d440926ce2ec714b8b838ee8))


### Bug Fixes

* add Cmd+E to help view, align Claude install URLs, remove dead code ([ba61ffa](https://github.com/alltuner/factoryfloor/commit/ba61ffa4a0beba8527e9dd4dee3c456782f1f74c))
* add missing localization strings for Settings, HelpView, BrowserView, ProjectOverview ([489a7b8](https://github.com/alltuner/factoryfloor/commit/489a7b83e84cf25d93c58379446de7062373e637))
* address security audit findings ([13e846f](https://github.com/alltuner/factoryfloor/commit/13e846fa54d26ce1cf2e860b7d951b2d75e5b7f0))
* avoid worktree path collision for `/` vs `-` in names ([36ec6d5](https://github.com/alltuner/factoryfloor/commit/36ec6d557222b823eba067883dc12b4742185ecd))
* browser retry hint, dead retryBrowser notification, settings persistence ([0e2e439](https://github.com/alltuner/factoryfloor/commit/0e2e43959c17afbe351d051a834243f5681e3653))
* change workstream shortcuts to Ctrl+1-9 (Cmd+Shift collides with screenshots) ([c90bb91](https://github.com/alltuner/factoryfloor/commit/c90bb916b6ebadcd01766fdcf5a84904a913f998))
* correct embedded terminal selection coordinates ([80a72db](https://github.com/alltuner/factoryfloor/commit/80a72db0c546934a7decb958dd458ced558ec72d))
* disable wait-after-command, fix restart, add favicon sizes ([a0ecbb9](https://github.com/alltuner/factoryfloor/commit/a0ecbb92e0d11e7e8496776bc152dc6de5b60171))
* dispatch surfaceRegistry deinit removal to main thread ([e09edd3](https://github.com/alltuner/factoryfloor/commit/e09edd3d9517dc916d35aefbf46fdca213443999))
* drop redundant .atomic option in FilePersistence ([e95b36b](https://github.com/alltuner/factoryfloor/commit/e95b36baeb2cc6d7512826faae68904b19041c8c))
* eliminate AppleScript command injection in openInTerminal ([82df6f2](https://github.com/alltuner/factoryfloor/commit/82df6f2cc60c082f2c7fb7a8adb57cce1bac3320))
* explicitly free ghostty surface on restart to prevent launch failures ([a489892](https://github.com/alltuner/factoryfloor/commit/a4898929fb76a3d7242450ebc2a85505b1ac8d66))
* hide CLI install when already correctly installed ([1b1c7a1](https://github.com/alltuner/factoryfloor/commit/1b1c7a11a66db5bd4cfafc12fd5e75ca1020368e))
* improve worktree creation error message clarity ([3db0f24](https://github.com/alltuner/factoryfloor/commit/3db0f24ab08456066e470b53f30d75f3e3059549))
* improve worktree creation error message with specific failure reasons ([b85d39a](https://github.com/alltuner/factoryfloor/commit/b85d39a414032c41c51bf86d90516f5029d548d8))
* isolate test config storage from app roster ([e95916c](https://github.com/alltuner/factoryfloor/commit/e95916cfe38a3ae9807ded916c177e24a35f2328))
* localize all remaining hardcoded strings ([a611245](https://github.com/alltuner/factoryfloor/commit/a6112452102e4cc3d4f14237e957e0dfda7b9a14))
* make wait_after_command per-surface, restore agent respawn ([14689b3](https://github.com/alltuner/factoryfloor/commit/14689b30a65342a6fb228e5e2418cf30fbfb2dcb))
* mention all config formats in environment tab instructions ([743ac36](https://github.com/alltuner/factoryfloor/commit/743ac36d205108c4fcc659d00a32e9efe923c6c8))
* move ghostty callbacks out of main actor init ([a0ec131](https://github.com/alltuner/factoryfloor/commit/a0ec1314c65b55fc33c11ad7d0ff9f97631b4889))
* normalize detached HEAD branch name to nil ([339917f](https://github.com/alltuner/factoryfloor/commit/339917fe63328113db508fdf8ad6dc5a123c2921))
* pin third-party CI actions to commit SHAs ([aebdb70](https://github.com/alltuner/factoryfloor/commit/aebdb7080cea6e0edd94a6212d15f880ae7fb32b))
* pretty-print JSON config files for readability ([72092b2](https://github.com/alltuner/factoryfloor/commit/72092b2fbe98cba17df91fa3a84f9d83c66629db))
* prevent env scripts from respawning, add help view links ([6001cec](https://github.com/alltuner/factoryfloor/commit/6001cec83a82f4b7320a85a030c6b82772b28087))
* prevent git flag injection via names starting with dash ([8804fab](https://github.com/alltuner/factoryfloor/commit/8804fab9da62405ca3ddfedf7c9cf5f1c8ca0a79))
* prevent shell injection in TmuxSession.wrapCommand ([b9a26c2](https://github.com/alltuner/factoryfloor/commit/b9a26c25cdee2794e335a662c9bee2bfe3d5418c))
* prevent surfaceRegistry use-after-free and Cmd+W monitor accumulation ([b681cd4](https://github.com/alltuner/factoryfloor/commit/b681cd44fda1078743238c7fde995648139dd749))
* proc_listchildpids returns count not bytes, add Stop button ([70f24b3](https://github.com/alltuner/factoryfloor/commit/70f24b31ff22026aae794292f04b6d6288951d1e))
* propagate errors from FilePersistence.writeAtomically instead of swallowing ([7bbea7f](https://github.com/alltuner/factoryfloor/commit/7bbea7ff5ec2e040bddba426008ca9377d67999d))
* rebuild cached claude command when workstreamName changes ([b0be7e0](https://github.com/alltuner/factoryfloor/commit/b0be7e07d4ba114527ad25ea22aa12d3e18d8d14))
* remove .factoryfloor/config.json, fix website i18n and nav ([79d9776](https://github.com/alltuner/factoryfloor/commit/79d97760e905ecad4c7facecb656832da5e6102e))
* remove cat workaround, fix env script restart timing ([e98cd5b](https://github.com/alltuner/factoryfloor/commit/e98cd5b7becb56342dee25ef21409947aa6a7b9f))
* remove hard cap on surface cleanup in removeWorkstreamSurfaces ([5ea7ea2](https://github.com/alltuner/factoryfloor/commit/5ea7ea208f50e2b92815ac6dbc138a460bb572ee))
* remove redundant codesign --deep --force on .app bundle ([f44028c](https://github.com/alltuner/factoryfloor/commit/f44028c740655d267e9f6ce354c8817b710e7ebf))
* remove wait_after_command override, let ghostty use its default ([3610a86](https://github.com/alltuner/factoryfloor/commit/3610a86a9af31fc786738ce039d06975e0168310))
* rename "Projects Removed" alert to "Projects Not Found" and use comma-separated list ([0d09a84](https://github.com/alltuner/factoryfloor/commit/0d09a849049dbf247c0523f8e0baf85d27dc1f1b))
* replace favicon PNGs with alltuner icons, kill tmux on restart ([af7adc9](https://github.com/alltuner/factoryfloor/commit/af7adc91ebcd42dd5b10b8a9b9262a3e47530c3e))
* replace predictable /tmp filenames with shell variables in CI ([102b3fc](https://github.com/alltuner/factoryfloor/commit/102b3fc9865d3af853a46df59165ffed7e9dd0b1))
* resolve relative image paths in markdown info view ([21807de](https://github.com/alltuner/factoryfloor/commit/21807dedc794b836107f6b74e08f57a887796e08))
* restore keyboard focus rings on browser nav buttons ([e22b4b9](https://github.com/alltuner/factoryfloor/commit/e22b4b9df358a2f2de77cc086dd555d5b31744c2))
* restore native mouse behavior in tmux terminals ([a455855](https://github.com/alltuner/factoryfloor/commit/a4558559fcc13e740f75b0b14becd71e8a90a286))
* restore tmux environment sessions ([d606c1d](https://github.com/alltuner/factoryfloor/commit/d606c1d87f0afdcf692dcc4c5a84692d4605aac0))
* revert CI action SHA pinning to version tags, fix deinit deadlock ([5027aa2](https://github.com/alltuner/factoryfloor/commit/5027aa2615a42273bfac4958d182b169db335284))
* rewrite website translations as native copywriting ([c3af758](https://github.com/alltuner/factoryfloor/commit/c3af7585af24b7303de6ca7f3b40ea0558862d5b))
* scope CI permissions per job for least privilege ([2711fae](https://github.com/alltuner/factoryfloor/commit/2711fae56bc9e510158d4c2dcbdb2f4eec32dd11))
* show alert when adding workstream to non-git directory ([b3356dd](https://github.com/alltuner/factoryfloor/commit/b3356dd53dc8706b1fb43d6921c4ae8b256c7756))
* show error dialog when ghostty fails to initialize ([991214b](https://github.com/alltuner/factoryfloor/commit/991214b6bd9896c43e87e3197c7f923e664217ce))
* show error when worktree creation fails ([1af1cce](https://github.com/alltuner/factoryfloor/commit/1af1cce6e10b39a71c313282294961212079b809))
* show pointer cursor on sidebar bottom buttons ([a185708](https://github.com/alltuner/factoryfloor/commit/a185708fa6762d9fbd0bdf1f241588ec80dadd5c))
* sidebar bottom bar always visible, not clipped by drop zone ([13c057b](https://github.com/alltuner/factoryfloor/commit/13c057b4d63c542116dc100d27242fc6f269347d))
* sign bundled ff-run and stabilize project identity ([aa2d863](https://github.com/alltuner/factoryfloor/commit/aa2d863c34338568d981dbcd5386e90864390a62))
* skip doc tabs for markdown files smaller than 20 bytes ([4e406c6](https://github.com/alltuner/factoryfloor/commit/4e406c695659b3c1972308a3746464ef037d9e8a))
* sleep after env script exits instead of returning to shell ([bb147b2](https://github.com/alltuner/factoryfloor/commit/bb147b2d2e7f434084a912740a645ac2447420d0))
* split tmux/non-tmux env terminal approach, fix rebuild loop ([cc5ee14](https://github.com/alltuner/factoryfloor/commit/cc5ee1482e0cf50fe0490dded9d2c5bf1733a8c8))
* stop swallowing Gatekeeper failures in release script ([7c8b5e5](https://github.com/alltuner/factoryfloor/commit/7c8b5e5c9b247a582b770dafdd23ada50e0c000b))
* surface cleanup now covers all prefixes and generation numbers ([eeb3dba](https://github.com/alltuner/factoryfloor/commit/eeb3dba8dd756125e258e706ff4212c1f42ebf43))
* swap env shortcuts (Rebuild ⌃⇧R, Start/Rerun ⌃⇧S) ([8efc198](https://github.com/alltuner/factoryfloor/commit/8efc198b45fc6a0992aaf448f4c6aa50cf8dbcad))
* translation audit across all 4 languages ([0c8c10c](https://github.com/alltuner/factoryfloor/commit/0c8c10c99f2d8dac0d1cf11a9dcb9f0c46588afd))
* update Buy Me a Coffee URL to alltuner account ([856b7fb](https://github.com/alltuner/factoryfloor/commit/856b7fbdeed1428250d5b2ec1a2cb32c9fd05162))
* use cat to keep env terminals open, add Rebuild/Rerun/Start labels ([32286f5](https://github.com/alltuner/factoryfloor/commit/32286f5b0bf12e6b06df4bdb3a8c12f452b6f415))
* use initialInput for all env terminals, fix tmux restart loop ([1e3b3cf](https://github.com/alltuner/factoryfloor/commit/1e3b3cf052e23732bf053c2acddefb4f6581471c))
* use initialInput instead of command for env scripts ([d7c70c9](https://github.com/alltuner/factoryfloor/commit/d7c70c9f47509365e0c3b3552d4430f02019a1dc))
* use keychain profile for CI notarization instead of CLI password ([115050a](https://github.com/alltuner/factoryfloor/commit/115050a70bad4a0de3a1899ffc6789429d6af5f1))
* use smaller font and colon in gh auth login hint ([9dfde67](https://github.com/alltuner/factoryfloor/commit/9dfde67281b786b77e19d8d5609908a5026d40e8))
* validate .env symlink source and fix derivedUUID comment ([4a79d74](https://github.com/alltuner/factoryfloor/commit/4a79d74740743170c7f7522f4cd851742fe9ffe4))
* **website:** add --cask to brew install commands ([efed35e](https://github.com/alltuner/factoryfloor/commit/efed35e39c6a91b550bcc1213d76e0fe43cd6b22))
* **website:** add Claude Code link in features, enable HTML in descriptions ([8cdbdee](https://github.com/alltuner/factoryfloor/commit/8cdbdee832e7682b4f2fb59b9f06cf1404cc4ec5))
* **website:** add Claude Code link in hero text, add tmux to credits ([822e712](https://github.com/alltuner/factoryfloor/commit/822e7129ba1b64801248ca282be2c7f62d02fae5))
* **website:** add copy-to-clipboard visual feedback on /get page ([6fef3b6](https://github.com/alltuner/factoryfloor/commit/6fef3b67315adac0539698338b57efe234d5846d))
* **website:** add upgrade command to /get page ([1da011a](https://github.com/alltuner/factoryfloor/commit/1da011a0eea156bd345aec2a60c1f67fbe175949))
* **website:** adjust skyline spacing (more top margin, less bottom gap) ([77f0a19](https://github.com/alltuner/factoryfloor/commit/77f0a19137190b2883a38c18377ef05ba94feedf))
* **website:** clarify that Claude Code sends code to Anthropic's API ([ae8d649](https://github.com/alltuner/factoryfloor/commit/ae8d64941f43f434b2a7dfbb3900da878e46ceda))
* **website:** compact footer and add sponsor link ([7cc5961](https://github.com/alltuner/factoryfloor/commit/7cc59614717310eda7d00307416aa7a92a592889))
* **website:** fix hreflang x-default, add privacy link, localize sponsor link ([781f0ac](https://github.com/alltuner/factoryfloor/commit/781f0aca05866467b32b7363e4944af5f425b1b4))
* **website:** localize page titles, simplify config section ([e5e673e](https://github.com/alltuner/factoryfloor/commit/e5e673ee772ddf3bb216d38886bcc8d91b461da1))
* **website:** regenerate favicons from hi-res 1024x1024 source ([bab5c34](https://github.com/alltuner/factoryfloor/commit/bab5c34af0a3ab2e291367158d618b88b2c2e1e0))
* **website:** reorder sponsor page, financial support first ([ddd02d1](https://github.com/alltuner/factoryfloor/commit/ddd02d159eb52906646a24c7e7c82d9515fbc0a9))
* **website:** sponsor page sections, ghostty URL, remove duplicate credit ([9966a76](https://github.com/alltuner/factoryfloor/commit/9966a7633da06bb9e6e5c188d000bd4aa81180f7))
* **website:** tighten skyline viewBox to match terminal preview width ([5fb9fb5](https://github.com/alltuner/factoryfloor/commit/5fb9fb5e6f311ee430e7d9e098dcbd5af328932a))
* **website:** translate sponsor page to all 4 languages ([9b906f3](https://github.com/alltuner/factoryfloor/commit/9b906f3352efacc5a1a6c8693b4ac5f75654f641))
* **website:** translate sponsor page to all 4 languages ([2573ebd](https://github.com/alltuner/factoryfloor/commit/2573ebd6f7de4f966070249540825e6819832d89))
* **website:** update built CSS ([f4a0153](https://github.com/alltuner/factoryfloor/commit/f4a015345077c64731d03a7e280b56fd16c276e9))
* **website:** update favicons from alltuner.com ([cec8a2d](https://github.com/alltuner/factoryfloor/commit/cec8a2daaa0b5dab400f6c1df0c69733239caa14))
* **website:** update OG image to correct dimensions (1669x630) ([72c3caf](https://github.com/alltuner/factoryfloor/commit/72c3cafc83d8e3dd0da95cc6c9737d4076326693))
* **website:** update OG image to standard 1200x630 dimensions ([e9100dc](https://github.com/alltuner/factoryfloor/commit/e9100dc4da84a89cc824b649a39aa29a3ee026d9))
* **website:** update stylesheet ([4b75d80](https://github.com/alltuner/factoryfloor/commit/4b75d80f53cd00be11379fcb8e57ceac797697f5))
* **website:** use descriptive homepage title for SEO ([77088bb](https://github.com/alltuner/factoryfloor/commit/77088bbe9c138eea72466536a9d07f7631c6cd27))
* **website:** use proper hero title for CA/ES ([e8e3ea5](https://github.com/alltuner/factoryfloor/commit/e8e3ea5511fcd1ed36e56d0481b68c5edc9f2cbd))


### Refactoring

* consolidate duplicated performArchive into shared function ([68b6885](https://github.com/alltuner/factoryfloor/commit/68b6885e0636e4ae88a375cfd93779816e180fd2))
* extract abbreviatePath into shared String extension ([5dcf9a4](https://github.com/alltuner/factoryfloor/commit/5dcf9a47329e73e7b48abb61d1cd7df8ce743d4e))
* move derivedUUID to PathUtilities ([7035f33](https://github.com/alltuner/factoryfloor/commit/7035f33fbeb423056d106b80c3520faf9830e444))
* move persistence from UserDefaults to JSON files ([d79a80b](https://github.com/alltuner/factoryfloor/commit/d79a80b8209104ad0603eb946fd09adec9653f51))
* move retroactive Identifiable conformances to PathUtilities ([12f47a7](https://github.com/alltuner/factoryfloor/commit/12f47a7c953bfa44bf6c9560192def1c1e74d445))
* remove dead code and misleading async ([089ab29](https://github.com/alltuner/factoryfloor/commit/089ab29fe41032ee2ef1d1e87e27f1b50f1ca2a3))
* remove emdash/conductor/superset config compatibility ([ddcb924](https://github.com/alltuner/factoryfloor/commit/ddcb92473b291b45acd546de73cf588cf4baaa74))
* remove emdash/conductor/superset, make run script on-demand ([c2272c7](https://github.com/alltuner/factoryfloor/commit/c2272c728c49de45b6d3ee3faaf923e6033940f3))
* remove redundant objectWillChange handler for cachedClaudeCommand ([6a41461](https://github.com/alltuner/factoryfloor/commit/6a41461c69deebfa1460610f97b2799557e4dc24))
* rename bridging header, pin ghostty v1.3.1, modernize project ([c78270c](https://github.com/alltuner/factoryfloor/commit/c78270c70474277259a64284d2da599311dd35a1))
* **website:** remove dead HTML content from homepage ([5e8f015](https://github.com/alltuner/factoryfloor/commit/5e8f0153d9fb7c71535c56fe4720d49dfbc8200f))


### Performance

* cache projectIndex/workstreamIndex in ProjectSidebar ([b275ffa](https://github.com/alltuner/factoryfloor/commit/b275ffac0178bc607546a61adb501b3f3e600675))
* consolidate polling timers ([4e816e1](https://github.com/alltuner/factoryfloor/commit/4e816e19fd90f065afdf6b192f1a724e689d816c))
* occlude non-visible terminal surfaces to save GPU ([e1cf600](https://github.com/alltuner/factoryfloor/commit/e1cf60063abc2460fb8d80c013283b663a899da4))
* parallelize git subprocess calls in refreshPathValidity ([63671ba](https://github.com/alltuner/factoryfloor/commit/63671ba3c89c8550db901ab9f015ebb8898a9ed4))


### Miscellaneous

* add OG banner design to future TODO ([07fea3c](https://github.com/alltuner/factoryfloor/commit/07fea3cdcd61b11ec3f7c6131fd0c039d5bfabba))
* clean up TODO list ([7caf9ad](https://github.com/alltuner/factoryfloor/commit/7caf9ada4f65d89159e2c05f61d3a1d1cf76d052))
* clean up TODO, deduplicate, record terminal lifecycle fixes ([c1ab179](https://github.com/alltuner/factoryfloor/commit/c1ab17979581712a1d43609b2098497642b815d8))
* consolidate TODO list, mark completed items ([ff0a2b2](https://github.com/alltuner/factoryfloor/commit/ff0a2b2d0af772a12fec29f09c72fcf1b5da8aeb))
* **deps:** update actions/checkout action to v6 ([#6](https://github.com/alltuner/factoryfloor/issues/6)) ([c9ea157](https://github.com/alltuner/factoryfloor/commit/c9ea157442af9f42b5b5238bfb20270fb3ca56e6))
* **deps:** update dependency macos to v15 ([#7](https://github.com/alltuner/factoryfloor/issues/7)) ([67754f9](https://github.com/alltuner/factoryfloor/commit/67754f9ebb5fa2072977bd68f24f80c3d7416866))
* enable strict concurrency checks ([4b95cbe](https://github.com/alltuner/factoryfloor/commit/4b95cbeafe9308a7321475e697b0ef577cfe1945))
* flip project to swift 6 ([bf0c227](https://github.com/alltuner/factoryfloor/commit/bf0c227347349f7386310a65e22182f4ba546080))
* increase CLI sponsor message frequency to 1 in 2 runs ([9740718](https://github.com/alltuner/factoryfloor/commit/97407182ca13ed419c0678c8d6bbb361807e314a))
* mark CI scoping, onboarding, and persistence migration as done ([5923068](https://github.com/alltuner/factoryfloor/commit/5923068ab32f61d96c724ae998a2d6007b96d05a))
* mark completed items in TODO ([e3fbc45](https://github.com/alltuner/factoryfloor/commit/e3fbc4525ec79137c272c8b204d192c78b48c5a6))
* mark completed TODO items from latest parallel batch ([e467b93](https://github.com/alltuner/factoryfloor/commit/e467b936b1fe437fd6bf44f02ef7714b560b3d4a))
* mark completed TODO items from parallel agent work ([689a334](https://github.com/alltuner/factoryfloor/commit/689a334bfe950bd28bfa02124c193b96a68f6786))
* mark Homebrew tap as done in TODO ([a10ff74](https://github.com/alltuner/factoryfloor/commit/a10ff74b57924e693155bc4ae926983e1a8b45c1))
* mark port detection as implemented, update TODO ([7f530be](https://github.com/alltuner/factoryfloor/commit/7f530befd7a6d0f9b7051ca249c3a8e5932fc73e))
* mark projectIndex caching as done ([b911cb7](https://github.com/alltuner/factoryfloor/commit/b911cb72088f84e29aa29c6316ce8abd95af8cb1))
* mark round 2 fixes done, add release routine documentation task ([9b6457e](https://github.com/alltuner/factoryfloor/commit/9b6457e64e9752c77fc0ed2ce38c58e81bf9d7bd))
* mark round 2/3 UX and website fixes as done ([2435d54](https://github.com/alltuner/factoryfloor/commit/2435d549c158a96329b7fdf470dddf7c4acbc365))
* move distribution and release docs to pre-release ([6658477](https://github.com/alltuner/factoryfloor/commit/66584772bbaf469c8de57ada890e038f8c805789))
* remove node_modules from repo, add to .gitignore ([6753168](https://github.com/alltuner/factoryfloor/commit/675316869598b330bc80488216aaf4559146914e))
* triage TODO for pre-release push ([eda0c40](https://github.com/alltuner/factoryfloor/commit/eda0c40d78bc885e851e93f825ec94fce99902f2))
* update style ([3b1b9fa](https://github.com/alltuner/factoryfloor/commit/3b1b9fad00b42a913ee50449d41f28ff9eaa8a42))
* update todo ([77bbdcf](https://github.com/alltuner/factoryfloor/commit/77bbdcfba75da3db14cf07b78cbd7dc1082a71e6))
* update TODO with round 2 fixes and new planning tasks ([94514db](https://github.com/alltuner/factoryfloor/commit/94514db959f149b463d858e0a292d5605710e1e8))
* update TODO, remove stale config.json reference ([805e3f1](https://github.com/alltuner/factoryfloor/commit/805e3f12cbcec6ce1a62731682750e64bdc8b60a))


### Documentation

* add CONTRIBUTING.md and CODE_OF_CONDUCT.md ([ae5694f](https://github.com/alltuner/factoryfloor/commit/ae5694f234fac7d67e99db801e76279fc69e5580))
* add credits section to README and update TODO ([24aa040](https://github.com/alltuner/factoryfloor/commit/24aa040102afe5425b9198a0579c8108041e4ffd))
* add distribution and auto-update strategy ([1e33fdf](https://github.com/alltuner/factoryfloor/commit/1e33fdf8e37b27f18335482784fd1f1a36977243))
* add remaining audit findings to TODO ([e8381bb](https://github.com/alltuner/factoryfloor/commit/e8381bbc06527a105ea8163672e40603698f3f6e))
* add round 2 audit findings to TODO ([7e5d8e2](https://github.com/alltuner/factoryfloor/commit/7e5d8e2ec1885c366049f1dd4f7522011ef44757))
* add slow background polling fallback for port detection ([37a9cec](https://github.com/alltuner/factoryfloor/commit/37a9cecd5d1f3151e4c18b3270f7152444516bd9))
* add support section to README ([f75de3d](https://github.com/alltuner/factoryfloor/commit/f75de3d2e05bd73c870a3b58f97cc2be3202567d))
* add Swift 6 strict concurrency migration plan ([97193fd](https://github.com/alltuner/factoryfloor/commit/97193fdb753a26e036bc16e60b4b714e69d922b0))
* clarify ff-run crash recovery (user hits Rerun, no special handling) ([78cffae](https://github.com/alltuner/factoryfloor/commit/78cffae2aaa014bb8a24a80003368754f3e4f204))
* comprehensive TODO from security and architecture audit ([a2032da](https://github.com/alltuner/factoryfloor/commit/a2032da665e541c3a5f44915c9fcb53c3820b2fd))
* comprehensive TODO rewrite, add missing items ([275f839](https://github.com/alltuner/factoryfloor/commit/275f839ba0b0f40080f1b170843953cd994828b1))
* consolidate distribution docs ([9678046](https://github.com/alltuner/factoryfloor/commit/9678046f447707208eb68fabd3ab7a3f870ce7ed))
* consolidate port detection into final implementation plan ([3f351c4](https://github.com/alltuner/factoryfloor/commit/3f351c4e3db96b9db755e7d8f16182a7687cec21))
* fix README install/upgrade instructions, update CLAUDE.md ([8286c99](https://github.com/alltuner/factoryfloor/commit/8286c9939536cdab3a3bea1743c4fe1545c3d493))
* recommend public_repo scope for HOMEBREW_TAP_TOKEN ([36fc5c5](https://github.com/alltuner/factoryfloor/commit/36fc5c5bac32f68f17ef15dfee6d7f832fa6f1cb))
* remove port detection disable setting question (not needed) ([3f1757b](https://github.com/alltuner/factoryfloor/commit/3f1757b686ed01197ab119d378b6614afc075ad6))
* rename CLAUDE.md to AGENTS.md, update README and TODO ([26dd2ad](https://github.com/alltuner/factoryfloor/commit/26dd2ad9de8591ad91cbb15b92c2eb291d37c6f6))
* scope crash reporting options and implementation plan ([e19d437](https://github.com/alltuner/factoryfloor/commit/e19d437d7204e55bc018cca41220c5f1d5900d09))
* scope port detection for run scripts ([bd49c43](https://github.com/alltuner/factoryfloor/commit/bd49c433db94049a72cbffc4530f053e8814ae78))
* update distribution.md with current CI workflow and release routine ([a7bb738](https://github.com/alltuner/factoryfloor/commit/a7bb73808c8c8b9d92e9645169d8c7b2c7d2a536))
* update README, AGENTS.md, website, TODO for port detection ([5e63d17](https://github.com/alltuner/factoryfloor/commit/5e63d171bb3a66ce52c984be168aebe98550b7b9))
* update shortcuts in README and CLAUDE.md ([c92817e](https://github.com/alltuner/factoryfloor/commit/c92817e2f17ac225ae4ffaeca52b11101f74aa64))
* use FSEvents instead of polling for port detection state ([2510b6f](https://github.com/alltuner/factoryfloor/commit/2510b6f3222b016917b1a471ab858aef75c50ef9))


### CI/CD

* add weekly Ghostty compatibility test workflow ([6ab12f6](https://github.com/alltuner/factoryfloor/commit/6ab12f68354bd681ced75408ace18cfde03672cd))
* automate build, sign, notarize, DMG, and release upload ([ac60ae1](https://github.com/alltuner/factoryfloor/commit/ac60ae152066eb1d71bc8625f3cd16296accaabc))
