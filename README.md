# ClaudeNotch

A lowkey Dynamic Island for Claude on macOS. While Claude works, a small spinner and timer sit beside the notch. When it finishes you get a checkmark, and when it asks for permission you can tap Allow or Deny right there.

![Working](screenshots/render/3-working-progress.png)

## Running it

Needs macOS 13 or later and Xcode or the Command Line Tools.

```bash
swift build
.build/debug/ClaudeNotch --debug             # log scans and state changes
.build/debug/ClaudeNotch --demo              # loop through every state
.build/debug/ClaudeNotch --show permission   # hold one state (working | done | permission)
.build/debug/ClaudeNotch --render screenshots/render   # PNG of every state
swift run ax-probe dump                      # dump the Claude app's accessibility tree
```

The terminal you run it from needs Accessibility access (System Settings › Privacy & Security › Accessibility) to read the Claude app.
