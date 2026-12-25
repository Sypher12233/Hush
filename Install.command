#!/bin/bash
# Builds Hush on this Mac and puts it in your own Applications folder.
cd "$(dirname "$0")" || exit 1
if [ -d "$HOME/Applications/Hush.app" ]; then echo "Updating Hush. Your settings are kept."; else echo "Installing Hush for the first time"; fi
if ! xcrun --find clang >/dev/null 2>&1; then
  echo "Apple's free Command Line Tools are needed. A window will open: click Install."
  echo "When it finishes, run this again."
  xcode-select --install 2>/dev/null
  read -r -p "Press Return to close. "; exit 1
fi
LOG="$PWD/build.log"; APP="$HOME/Applications/Hush.app"; TMP="$(mktemp -d)/Hush.app"
mkdir -p "$TMP/Contents/MacOS" "$TMP/Contents/Resources" "$HOME/Applications"
sw_vers > "$LOG"
if ! xcrun clang -fobjc-arc -O2 -mmacosx-version-min=12.0 main.m -o "$TMP/Contents/MacOS/Hush" \
  -framework Cocoa -framework WebKit -framework JavaScriptCore -framework QuartzCore \
  -framework ServiceManagement -framework Carbon -framework IOKit -framework CoreAudio >> "$LOG" 2>&1; then
  grep -A3 "error" "$LOG" | head -40
  echo "The build failed. The full output is in build.log in this folder."
  read -r -p "Press Return to close. "; exit 1
fi
cp Info.plist "$TMP/Contents/"; cp engine.js quotes.js ui.html card.html guard.sh Hush.icns "$TMP/Contents/Resources/"
codesign --force --sign - "$TMP" >> "$LOG" 2>&1
pgrep -xq Hush && { open 'hush://quit'; sleep 3; pkill -x Hush; }
# macOS ties the keyboard permission to one exact build. Clear it after a change, or Hush looks allowed but is not.
cmp -s "$APP/Contents/MacOS/Hush" "$TMP/Contents/MacOS/Hush" || tccutil reset Accessibility local.hush.display >/dev/null 2>&1
rm -rf "$APP"
if mv "$TMP" "$APP" && open "$APP"; then
  echo "installed OK" >> "$LOG"
  echo "Done. Hush is in your menu bar (the hazy sun)."
else
  echo "Hush was built but could not be opened from $APP"; exit 1
fi
