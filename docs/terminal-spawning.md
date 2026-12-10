# Terminal Spawning Architecture

> **Status: partly verified.** Checked against the code on 2026-12-09: every
> file path and named symbol below exists, and the setup surface and its tmux
> role, which no longer exist, have been removed. The tmux socket and cache
> directory are `AppConstants.appID` — `atelier-debug` in a debug build, not the
> `atelier` the wrapping example shows. The finer detail (flag lists, tmux
> config values, the exact wrapping strings) was not re-verified line by line;
> read the cited source before relying on it.

## How Ghostty Receives a Command

`TerminalView` (Sources/Terminal/TerminalView.swift) creates a
`ghostty_surface_config_s` struct via the C API and sets three key fields:

- `config.command` -- the shell command string Ghostty will spawn
- `config.working_directory` -- the worktree path
- `config.env_vars` / `config.env_var_count` -- environment variables

It then calls `ghostty_surface_new(app, &cfg)` to create the terminal surface.
The command is passed as raw shell syntax; Ghostty's platform layer handles
execution.

## Environment Variables

`Workstream.Environment.variables()` (Sources/Models/WorkstreamEnvironment.swift)
builds the environment injected into every workstream terminal:

| Variable | Value |
|----------|-------|
| `ATELIER_PROJECT` | Project name |
| `ATELIER_WORKSTREAM` | Workstream name |
| `ATELIER_PROJECT_DIR` | Project root directory |
| `ATELIER_WORKTREE_DIR` | Worktree / working directory |
| `ATELIER_PORT` | Port number derived from working directory |
| `ATELIER_DEFAULT_BRANCH` | Default branch (main, master, etc.) |

For non-tmux terminal tabs, `TMUX` and `TMUX_PANE` are explicitly cleared to
prevent session inheritance from a parent tmux.

## The Three Terminal Types

### 1. Coding Agent (`.agent` tab)

`buildClaudeCommand()` in TerminalContainerView constructs the command:

- `claude --resume <sessionID>` (or `--session-id` for a fresh session)
- `--dangerously-skip-permissions` if bypass flag is set
- `CommandBuilder.withFallback()` provides graceful fallback from resume to fresh

### 2. Run Session

`DevCommand.Resolver` resolves it — the per-workstream override, else the
`execution.process-compose.yaml` located for the project — and it only starts when the
user clicks "Start". A project's `prepare` phase runs headless
through `ProcessCompose.PhaseExecutor` rather than in a surface; see
`docs/agents/execution-and-config.md`.

If the atelier-run launcher is available, the command is wrapped as:

```
atelier-run --workstream-id <uuid> -- shell -lic 'command'
```

The launcher `exec`s the user's command (preserving PID and PTY) while forking a
monitor child that polls for listening TCP ports via `proc_*` APIs and writes
state to `~/Library/Caches/<appID>/run-state/<workstream-id>.json`.

## Tmux Mode vs Non-Tmux Mode

### Non-tmux

The command goes straight to Ghostty. The terminal dies with the surface.

### Tmux

`TmuxSession.wrapCommand()` (Sources/Models/TmuxSession.swift) wraps everything:

```
shell -lc "exec sh -c '
  (tmux -L atelier start-server;
   tmux -L atelier source-file /path/to/tmux.conf;
   tmux -L atelier set-hook -gu pane-died);
  exec tmux -L atelier new-session -A -s <session> [-e VAR=VAL ...] <command>
'"
```

Key details:

- **Dedicated socket** `-L <appID>` isolates from the user's tmux.
- **Session naming**: `<appID>/project/workstream/role` where role is
  `agent` or `run`.
- **`new-session -A`** attaches to an existing session if present, providing
  persistence across app restarts.
- **Env vars** are passed via `-e` flags on the tmux command.
- **Config**: no status bar, no prefix key, mouse passthrough,
  `remain-on-exit on`, 50k line scrollback.

## Full Wrapping Chain

Worst case for the run session with tmux (3 layers):

```
User clicks "Start"
  -> runScriptCommand():
       "atelier-run --workstream-id UUID -- shell -lic '...'"
  -> TmuxSession.wrapCommand():
       "shell -lc 'exec sh -c ...tmux new-session...'"
  -> TerminalView(command: finalCommand)
  -> ghostty_surface_config.command = finalCommand
  -> Ghostty spawns shell
```

## Surface Lifecycle

Surfaces are cached by UUID in `TerminalSurfaceCache`. IDs are deterministic:

| Type | Surface ID |
|------|------------|
| Agent | workstreamID directly |
| Run | `derived(workstreamID, "env-run-{generation}")` |
| Terminal tabs | `derived(workstreamID, "terminal-{count}")` |

Run script generation increments on restart, forcing a new surface. Agent
surfaces auto-respawn on close; terminal tabs close and remove themselves.

## Workstream Creation to Running Terminal

1. User clicks "+" in sidebar -> `addWorkstream()` creates git worktree,
   generates name, creates `Workstream` model.
2. `ContentView` sets selection to the new workstream, renders
   `TerminalContainerView`.
3. `TerminalContainerView.onAppear` builds the claude command, resolves the dev
   command and the port plan, computes env vars, restores or initializes tabs.
4. `preloadSurfaces()` creates the agent's `TerminalView` before the UI is
   visible.
5. `SingleTerminalView` (NSViewControllerRepresentable bridge) adds the
   `TerminalView` as a subview, constrains it to fill, and optionally makes
   it first responder.
6. Ghostty renders to the view's CALayer and processes input events forwarded
   by `TerminalView`.

## Key Files

| File | Role |
|------|------|
| `Sources/Terminal/TerminalApp.swift` | Ghostty app lifecycle, runtime callbacks |
| `Sources/Terminal/TerminalView.swift` | NSView hosting Ghostty surface, input handling |
| `Sources/Views/TerminalContainerView.swift` | Tab management, surface cache, command building |
| `Sources/Models/CommandBuilder.swift` | Shell command escaping and construction |
| `Sources/Models/TmuxSession.swift` | Tmux session naming, command wrapping, config |
| `Sources/Models/DevCommand.swift` | Resolves the dev command (override, else process-compose) |
| `Sources/Models/ProcessCompose/PhaseRunner.swift` | Builds the process-compose command for each phase |
| `Sources/Views/ExecutionTabView.swift` | UI for the run pane |
| `Sources/Models/ProcessCompose/RunSession.swift` | The per-workstream run session and its launch |
| `Sources/Models/RunLauncher.swift` | atelier-run binary discovery and command wrapping |
| `Sources/Launcher/main.swift` | Port monitor implementation |
| `Sources/Models/WorkstreamEnvironment.swift` | Environment variable injection |
