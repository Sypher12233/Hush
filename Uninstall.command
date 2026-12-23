#!/bin/bash
pgrep -xq Hush && { open 'hush://quit'; sleep 3; pkill -x Hush; }
rm -rf "$HOME/Applications/Hush.app" "$HOME/Library/Application Support/Hush"
tccutil reset Accessibility local.hush.display >/dev/null 2>&1
defaults delete local.hush.display >/dev/null 2>&1
echo "Hush is removed. Your screen is back to normal."
