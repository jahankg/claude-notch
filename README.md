# ClaudeNotch

A quiet Dynamic Island for Claude on macOS.

While Claude works, a small spinner (or progress ring) and a timer sit beside the notch. When it finishes you get a checkmark. When it asks for permission, a card drops out of the notch and you can answer Allow or Deny right there, without switching windows.

| | |
| --- | --- |
| ![Working](screenshots/render/3-working-progress.png) | ![Done](screenshots/render/5-done.png) |
| ![Permission](screenshots/render/6-permission.png) | ![Usage](screenshots/render/7-usage-hover.png) |

ClaudeNotch is an independent open-source project. It isn't made by or affiliated with Anthropic.

## Features

- **Follows both kinds of Claude**
  - the **Claude desktop app** (chats, projects and project threads, the Code tab), read through the macOS Accessibility API;
  - **Claude Code** (terminal, VS Code, the desktop app's Code tab), through Claude Code hooks.
- **Live status in the notch**

  | Notch | Meaning |
  | --- | --- |
  | Spinner + timer | Claude is working. Hover to see the current step, or every active chat when several are running. |
  | Filling ring | One chat is working through a checklist ("Step 2 of 5", or Claude Code's todo list). |
  | Green check | Claude finished. |
  | Card with Deny / Allow | Claude is asking for permission. Click, or press ⌃⌥D / ⌃⌥A. |
  | Orange dot | A chat is waiting on you. |
  | Hover while idle | Plan usage (5-hour and weekly limits) and today's Claude Code tokens. |

- **Answer permission prompts from the notch.** The notch never takes keyboard focus, so whatever you're typing in keeps it.
- **Tap to jump** to that conversation, terminal or VS Code window.
- **Works without a notch.** On other displays the island becomes a small floating pill under the menu bar:

  ![Pill](screenshots/render/9-pill-working.png)

- **Stays put** while you swipe between Spaces, and keeps reading Claude when it's hidden (⌘H), behind other windows or on another Space.
- **Quiet by default.** There's no sound unless you turn it on, and while a Focus is on it shows no checkmark either.

## Requirements

- macOS 13 Ventura or later. On a Mac without a notch you get the floating pill.
- Xcode 15.3 or later, or the matching Command Line Tools (Swift 5.10+).
- The [Claude desktop app](https://claude.ai/download), [Claude Code](https://code.claude.com/docs), or both.

## Install

```bash
git clone https://github.com/jahankg/claude-notch.git
cd claude-notch
make app        # builds build/ClaudeNotch.app (release, ad-hoc signed)
make install    # optional: copies it to /Applications
```

Open ClaudeNotch. It has no Dock icon; look for ✦ in the menu bar.

### Permissions

- **Accessibility** (needed for the Claude desktop app). ClaudeNotch uses it to read the app's window (the sidebar's "Running" labels, the Stop button, permission prompts, the usage button) and to press Allow or Deny when you tap them in the notch. Until you grant it, the ✦ menu shows "Allow Accessibility Access…".
- **Focus status** (optional). macOS asks once. It's only used to stay quiet while a Focus is on.
- **Nothing else.** No Screen Recording, no network, no keyboard monitoring. ⌃⌥A / ⌃⌥D are Carbon hot keys, which need no permission, and they're registered only while a permission card is showing.

### Connect Claude Code (optional)

✦ → **Install Claude Code Hooks…** (or Settings → Claude Code → Install…) copies the small `notch-hook` helper to `~/.claude-notch/bin/`. It then adds entries to `~/.claude/settings.json` for `UserPromptSubmit`, `PreToolUse`, `PermissionRequest`, `Notification`, `Stop` and `SessionEnd`. Your existing hooks are kept, and a backup is saved next to the file. Uninstalling removes only ClaudeNotch's entries.

The helper talks to the app over `~/.claude-notch/notch.sock`, which only your user can open. If ClaudeNotch isn't running, the helper exits at once with no output, so Claude Code behaves exactly as it would without it. A permission request waits for the notch (30 s by default, adjustable in Settings) and then falls back to Claude Code's own prompt.

To try it in a single project first:

```bash
build/ClaudeNotch.app/Contents/MacOS/ClaudeNotch --install-hooks path/to/project/.claude/settings.local.json
```

## Usage

Once it's running there's nothing to do: start a chat in Claude or a session in Claude Code and the notch follows along.

### Settings

![Settings](screenshots/render/settings.png)

- Launch at login (bundled app only)
- Which display to use: the notch display, or the one you're working on
- Usage on hover (on by default)
- Preview of Claude's latest line on hover (off by default, because it puts chat text on screen)
- Tap to jump
- How long the checkmark stays
- A soft sound when Claude finishes (off by default)
- Respect Focus / Do Not Disturb: no sound and no checkmark while a Focus is on. Permission cards still show.
- How long a Claude Code permission card waits
- Install or uninstall the Claude Code hooks

### Command line

```bash
ClaudeNotch --debug                    # log scans and state changes (prints chat titles; nothing is saved)
ClaudeNotch --demo                     # loop through every state
ClaudeNotch --show permission          # hold one state: working | done | permission
ClaudeNotch --settings                 # open Settings at launch
ClaudeNotch --render <dir>             # write a PNG of every state and quit
ClaudeNotch --install-hooks <file>     # add the Claude Code hooks to a settings.json and quit
ClaudeNotch --uninstall-hooks <file>   # remove them and quit
```

The helper's wait can also be set per shell with `CLAUDE_NOTCH_WAIT=<seconds>`.

### Make targets

| Target | What it does |
| --- | --- |
| `make app` | Release build of `build/ClaudeNotch.app`, ad-hoc signed |
| `make run` | Build and open it |
| `make install` | Copy it to `/Applications` |
| `make zip` | `build/ClaudeNotch.zip` for a release |
| `make render` | Regenerate the PNGs in `screenshots/render` |
| `make clean` | Remove `build/` and `.build/` |

### Development

```bash
swift build
.build/debug/ClaudeNotch --debug
swift run ax-probe dump      # dump the Claude app's accessibility tree to probe-output/
swift run ax-probe watch     # log state changes live
```

## Project structure

```
Package.swift
Makefile                     build, sign and package the .app
Packaging/Info.plist
scripts/make-icon.swift      draws the app icon
screenshots/render/          PNGs from --render
Sources/
  ClaudeNotch/
    App.swift                entry point, menu bar item, wiring
    Activity.swift           merges every source and picks what the notch shows
    ClaudeScanner.swift      one pass over the Claude app's accessibility tree
    ClaudeDesktopSource.swift turns scans into sessions; presses Allow / Deny
    WindowFinder.swift       reaches Claude's windows on other Spaces
    HookServer.swift         Unix socket the hook helper talks to
    CodeHookSource.swift     Claude Code sessions from hook events
    HookInstaller.swift      adds / removes the hooks in settings.json
    NotchModel.swift         state, geometry and sizes of the island
    NotchView.swift          the island, permission card, hover list, usage view
    NotchWindow.swift        the non-activating panel over the notch
    SpaceLock.swift          keeps the panel still during Space switches
    ProgressRing.swift, Checkmark.swift
    Usage.swift              plan limits and Claude Code token counts
    Settings.swift, SettingsWindow.swift
    FocusWatcher.swift, HotKeys.swift, WindowRaiser.swift
    Demo.swift, StillRenderer.swift
  notch-hook/                the helper Claude Code runs for each hook event
  ax-probe/                  command-line Accessibility probe
```

## Tips

- **Notch stopped reacting after a rebuild?** The app is ad-hoc signed, so macOS treats each build as a new app. Remove ClaudeNotch from System Settings › Privacy & Security › Accessibility and add it again.
- **SwiftUI macro errors with only the Command Line Tools?** Point the build at an older SDK:

  ```bash
  make app SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
  ```

- **Detection broke after a Claude update?** Run `swift run ax-probe dump` and compare the labels with the ones `ClaudeScanner.swift` looks for.
- **Keep the Claude window open.** It can be hidden (⌘H), behind other windows or on another Space, but a closed window has nothing to read.

## Privacy

Nothing leaves your Mac. ClaudeNotch makes no network connections.

- It reads labels and prompt text from the Claude app's window to decide what to show, keeps them in memory, and saves none of it. The one exception is the last usage percentages, which are saved so the usage view survives a restart.
- It reads token counts (only the `usage` numbers and timestamps) from Claude Code's local transcripts in `~/.claude/projects`. If you turn on the hover preview, it also reads the first line of Claude's latest reply.
- `--debug` prints chat titles to the terminal. Nothing is written to disk.

## Limitations

- Claude on the web and on your phone isn't visible to it.
- It relies on the Claude app's accessibility labels ("Running", "Stop response", "Allow"…). An app update that renames them can break detection until ClaudeNotch catches up.
- Plan usage comes from the usage button in the Claude app's chat box. That button usually names one limit at a time, so the other limit is shown from the last time it appeared, until its reset time passes.
- In the desktop app, ClaudeNotch always presses the one-time "Allow", never "Always allow".
- If you decline Focus status access, ClaudeNotch can't tell whether a Focus is on.
- English UI labels only, for now.

## License

MIT. See [LICENSE](LICENSE).
