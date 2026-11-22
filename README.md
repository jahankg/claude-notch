# ClaudeNotch

A lowkey Dynamic Island for Claude on macOS. While Claude works, a small spinner and timer sit beside the notch. When it finishes you get a checkmark, and when it asks for permission you can tap Allow or Deny right there.

![Working](screenshots/render/3-working-progress.png)

It follows the Claude desktop app through the Accessibility API, and Claude Code through hooks.

## Install

Needs macOS 13 or later and Xcode or the Command Line Tools.

```bash
make app          # builds build/ClaudeNotch.app (ad-hoc signed)
make install      # optional: copies it to /Applications
```

Open ClaudeNotch and look for ✦ in the menu bar. It asks for Accessibility access, which it needs to read the Claude app's window and press Allow / Deny for you.

To connect Claude Code, use ✦ → Install Claude Code Hooks…

## Development

```bash
swift build
.build/debug/ClaudeNotch --debug             # log scans and state changes
.build/debug/ClaudeNotch --demo              # loop through every state
.build/debug/ClaudeNotch --show permission   # hold one state (working | done | permission)
make render                                  # PNG of every state into screenshots/render
swift run ax-probe dump                      # dump the Claude app's accessibility tree
```

## License

MIT. See [LICENSE](LICENSE).
