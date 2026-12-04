# ClaudeNotch: build a proper ClaudeNotch.app.
#
#   make app        build/ClaudeNotch.app (release build, ad-hoc signed)
#   make run        build it and open it
#   make install    copy it to /Applications (asks nothing; run it only if you want it there)
#   make zip        build/ClaudeNotch.zip for a GitHub release
#   make render     PNGs of every notch state into screenshots/render
#   make clean
#
# With only the Command Line Tools on a macOS 27 SDK, SwiftUI's macros may be
# missing; point SDKROOT at an older SDK, e.g.
#   make app SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk

APP      := build/ClaudeNotch.app
BIN      := .build/release
SIGN_ID  ?= -
ifdef SDKROOT
export SDKROOT
endif

.PHONY: app run install zip render clean

app: $(APP)

$(APP): Package.swift $(shell find Sources -name '*.swift') Packaging/Info.plist scripts/make-icon.swift
	swift build -c release --product ClaudeNotch
	swift build -c release --product notch-hook
	rm -rf $(APP) build/AppIcon.iconset
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp $(BIN)/ClaudeNotch $(BIN)/notch-hook $(APP)/Contents/MacOS/
	cp Packaging/Info.plist $(APP)/Contents/Info.plist
	swift scripts/make-icon.swift build/AppIcon.iconset
	iconutil -c icns build/AppIcon.iconset -o $(APP)/Contents/Resources/AppIcon.icns
	xattr -cr $(APP)
	codesign --force --sign "$(SIGN_ID)" $(APP)/Contents/MacOS/notch-hook
	codesign --force --sign "$(SIGN_ID)" --identifier io.github.claudenotch.ClaudeNotch $(APP)
	@echo "✓ $(APP)"

run: app
	open $(APP)

install: app
	rm -rf /Applications/ClaudeNotch.app
	cp -R $(APP) /Applications/
	@echo "✓ /Applications/ClaudeNotch.app — now allow it under System Settings › Privacy & Security › Accessibility"

zip: app
	cd build && rm -f ClaudeNotch.zip && ditto -c -k --keepParent ClaudeNotch.app ClaudeNotch.zip
	@echo "✓ build/ClaudeNotch.zip"

render:
	swift build --product ClaudeNotch
	.build/debug/ClaudeNotch --render screenshots/render

clean:
	rm -rf build .build
