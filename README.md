# Claude Sessions

A small macOS menu-bar app that shows every [Claude Code](https://docs.claude.com/en/docs/claude-code/overview) session running on your Mac, and tells you which ones are waiting for you.

<p>
  <img src="docs/screenshot-light.png" width="420" alt="Claude Sessions menu, light mode">
  <img src="docs/screenshot-dark.png" width="420" alt="Claude Sessions menu, dark mode">
</p>

- **One list for all sessions.** It covers sessions in Terminal, iTerm2, Ghostty, Warp, VS Code, Cursor, Zed, JetBrains IDEs and tmux, plus sessions started by the Claude desktop app (labelled *Desktop*).
- **Status per session.** Each one is *working*, *your turn*, *needs attention* (for example, waiting for a permission), or *idle*. Sessions that need you are sorted to the top.
- **Menu-bar icon.** The icon shows the session count and turns orange when a session needs attention. You can optionally get a notification too.
- **Details on each row.** Each row shows the project folder, where the session was started, uptime, last activity ("active 8s ago", "idle 12m") and the start of your last prompt.
- **Jump to a session.** Click a row to bring its app to the front: the exact tab in Terminal or iTerm2, the right pane in tmux, and the project's window in Zed, VS Code, Cursor, JetBrains IDEs and other apps.
- **Terminate a session.** Stops Claude Code and every process it started (shell commands, MCP servers, background dev servers…), after asking you first.
- **Quick actions.** Hover a row to open its folder in Finder or in a new Terminal window. Right-click it for more, such as copying the session ID.

Requires macOS 13 or later, on Apple Silicon or Intel. Not affiliated with Anthropic.

## Install

1. Download `ClaudeSessions-<version>.zip` from the [Releases](../../releases) page and double-click it to unzip.
2. Move **Claude Sessions.app** to your **Applications** folder.
3. Double-click it. The app isn't notarized by Apple, so macOS blocks it the first time ("Apple could not verify…"). Click **Done**.
4. Open **System Settings › Privacy & Security**, scroll down to the message about *Claude Sessions* and click **Open Anyway**. Then confirm (with Touch ID or your password) and click **Open**.

   Alternatively, run this once in Terminal, then open the app normally:
   ```sh
   xattr -dr com.apple.quarantine "/Applications/Claude Sessions.app"
   ```
5. The app has no Dock icon. Look for the **terminal icon with a number** in the menu bar.

### Turn on exact status (recommended)

Without hooks, status is *estimated* from activity, and the chips are drawn with a dashed outline. For exact status:

1. Click the menu-bar icon, then **Install hooks…**.
2. Review the dialog. It lists exactly what will be added. Click **Install**.
3. **Restart your Claude Code sessions** (or start new ones) if they don't switch to exact status on their own. Recent Claude Code versions pick up the new hooks in running sessions within a few seconds.

Installing hooks does three things:
- Backs up `~/.claude/settings.json` to `~/.claude/settings.json.claude-sessions-backup-<date>`.
- Copies a small shell script to `~/.claude/hooks/claude-sessions-hook.sh`.
- *Appends* one entry each to the `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `Notification`, `Stop` and `SessionEnd` hooks in `~/.claude/settings.json`.

Your existing settings and hooks are never removed or reordered. If `settings.json` isn't valid JSON, the app refuses to touch it.

The script is plain POSIX `sh` with no dependencies. It runs in about 20 ms, prints nothing, always exits 0, and writes one small file per session to `~/.claude/session-status/`.

| Hook event | Status |
| --- | --- |
| `SessionStart` | idle |
| `UserPromptSubmit`, `PreToolUse` | working |
| `Notification` | needs attention |
| `Stop` | your turn |
| `SessionEnd` | (file removed) |

### Options

- **Launch at login.** Ad-hoc signed apps are sometimes refused by macOS. If the toggle doesn't stick, add *Claude Sessions* under **System Settings › General › Login Items › Open at Login**.
- **Notify when a session needs me.** This posts a notification when a session starts needing attention. macOS asks for permission the first time. If no banners appear, check Focus / Do Not Disturb, or run the `--notifications --test` command below.

### Jumping to a session

Click a session to bring forward the app it runs in (or right-click it › *Show in …*). Then:
- **Terminal, iTerm2.** The session's tab is selected. The first time, macOS asks whether *Claude Sessions* may control Terminal (or iTerm2). If you click *Don't Allow*, the app is still brought forward, but not the exact tab. You can change this later under **System Settings › Privacy & Security › Automation**.
- **tmux.** The tmux client switches to the session's window and pane, and the terminal showing that client comes forward.
- **Zed, VS Code, Cursor, JetBrains IDEs and others.** The app comes forward. To pick the right window when the app has several open, Claude Sessions needs **Accessibility** access: it matches the window title against the session's folder. The menu offers to set this up when it would help.
- **Claude desktop app.** The app comes forward.

### Terminating a session

Hover a session and click ⊗ (or right-click it › *Terminate Session…*). The confirmation lists every process that will be stopped.
1. Claude Code gets a normal quit signal (SIGTERM), so it saves the conversation and shuts down its MCP servers itself.
2. Anything it started that is still running gets SIGTERM too.
3. Whatever ignores that is force-quit (SIGKILL).

Processes are identified by PID *and* start time, so an unrelated process that reused a PID is never touched. The terminal tab or editor stays open at a shell prompt. To continue the conversation later, run `claude --resume <session id>` in the same folder; the dialog shows the exact command.

## Uninstall

1. Click the menu-bar icon, then **Uninstall hooks**. This removes only this app's entries from `~/.claude/settings.json` (after another backup), deletes the hook script and the `~/.claude/session-status/` folder.
2. Turn off **Launch at login** if you turned it on.
3. Click **Quit**, then move **Claude Sessions.app** from Applications to the Trash.
4. Optional cleanup:
   - Delete the `~/.claude/settings.json.claude-sessions-backup-*` files once you no longer need them.
   - Run `defaults delete com.claudesessions.app` to remove the app's preferences.

## Privacy

Everything stays on your Mac. The app makes **no network connections** and has no analytics or telemetry. It only reads local information:

- The process list.
- The ends of the session transcripts in `~/.claude/projects/`, for the last activity time and prompt.
- Claude Code's `~/.claude/sessions/<pid>.json` files.
- Its own files in `~/.claude/session-status/`.

The only files it writes are its own hook script and state files. It edits `~/.claude/settings.json` only when you click **Install hooks…** or **Uninstall hooks** and confirm.

When you jump to a session it sends Apple Events to Terminal or iTerm2, runs `tmux` commands, or, with Accessibility access, raises the matching window. It sends signals to processes only when you confirm *Terminate*.

## How it works

- **Finding sessions.** The app enumerates processes with `libproc`. It finds the native `claude` binary and Node-based installs, and skips helpers that share the binary, such as Claude Code's built-in ripgrep or its Chrome integration. It reads each process's working directory and walks up the parent processes to name the app the session was started from.
- **Last activity and prompt.** These come from the newest transcript in `~/.claude/projects/<folder>/`. Only the end of the file is read.
- **Status.** It comes from the hook state files when present, otherwise it's estimated from transcript activity.
- **Refreshing.** The list refreshes every 3 seconds, and instantly when a hook writes a state file. While the menu is closed, the app does almost nothing: about 0.3% of one core.

## Build from source

You need only the Xcode Command Line Tools (`xcode-select --install`); Xcode itself isn't required.

```sh
scripts/build.sh             # → dist/Claude Sessions.app and dist/ClaudeSessions-<version>.zip
scripts/build.sh --install   # …and copy to /Applications and launch
```

The script builds a universal binary (arm64 + x86_64) when the toolchain supports it, otherwise one for the current Mac only, and says which. It ad-hoc signs the app and zips it. The bundle ID and version are set at the top of `scripts/build.sh` (`BUNDLE_ID`, `VERSION`). Both can also be overridden from the environment.

The executable also has a few command-line modes that are handy for debugging:

```sh
APP="/Applications/Claude Sessions.app/Contents/MacOS/ClaudeSessions"
"$APP" --list                     # print the sessions the app sees
"$APP" --hooks-plan [file]        # show what Install hooks… would change (optionally write the result to file)
"$APP" --install-hooks            # install without the dialog
"$APP" --uninstall-hooks          # uninstall without the dialog
"$APP" --jump <pid>               # bring the session's app (tab, pane or window) to the front
"$APP" --terminate <pid> [--yes]  # list what Terminate would stop; with --yes, stop it
"$APP" --notifications [--test]   # show macOS's notification settings for the app (optionally post a test banner)
"$APP" --render <dir> [--demo]    # draw the menu to PNGs (used for the screenshots above)
```

### Layout

```
Package.swift
Sources/ClaudeSessions/
  App/        entry point, status item and popover, store, CLI modes
  Detection/  libproc process scan, transcripts, hook state, Claude Code's registry
  Hooks/      settings.json merge (order-preserving JSON) and install/uninstall
  System/     paths, login item, notifications, directory watcher, jumping, terminating
  UI/         menu, rows, dialogs, menu-bar icon
Resources/    Info.plist template, the hook script, app icon
scripts/      build.sh, make-icon.swift
```

## License

[MIT](LICENSE). Not affiliated with Anthropic.
