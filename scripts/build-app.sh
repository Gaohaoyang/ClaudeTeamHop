#!/bin/bash
# Builds ClaudeTeamHop.app, signs it with a stable identity (so keychain "Always Allow" and the
# Accessibility grant survive rebuilds), installs it to ~/Applications and links the CLI.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
APP=build/ClaudeTeamHop.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/ClaudeTeamHop "$APP/Contents/MacOS/ClaudeTeamHop"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.teamhop.TeamHop</string>
  <key>CFBundleName</key><string>ClaudeTeamHop</string>
  <key>CFBundleDisplayName</key><string>ClaudeTeamHop</string>
  <key>CFBundleExecutable</key><string>ClaudeTeamHop</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>ClaudeTeamHop</string>
</dict>
</plist>
PLIST

IDENTITY="${TEAMHOP_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
if [ -n "$IDENTITY" ]; then
  codesign --force --sign "$IDENTITY" --identifier dev.teamhop.TeamHop "$APP"
else
  echo "No signing identity found; signing ad hoc (keychain access will be asked again after each rebuild)." >&2
  codesign --force --sign - --identifier dev.teamhop.TeamHop "$APP"
fi
codesign --verify --strict "$APP"

DEST="$HOME/Applications/ClaudeTeamHop.app"
mkdir -p "$HOME/Applications" "$HOME/.local/bin"
if pgrep -f "$DEST/Contents/MacOS/ClaudeTeamHop" >/dev/null; then pkill -f "$DEST/Contents/MacOS/ClaudeTeamHop" || true; sleep 1; fi
rm -rf "$DEST"
ditto "$APP" "$DEST"
ln -sf "$DEST/Contents/MacOS/ClaudeTeamHop" "$HOME/.local/bin/claudeteamhop"
echo "Installed $DEST (signed by: ${IDENTITY:-ad hoc}); CLI: ~/.local/bin/claudeteamhop"
