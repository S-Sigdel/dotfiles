#!/bin/bash
# macOS system settings that go with the mac/ package (not stowed; run once):
#   bash ~/stow/config/macos-defaults.sh
# None of this needs admin. Log out and back in afterwards so the keyboard
# shortcuts and trackpad gestures are picked up.
set -euo pipefail

# --- Workspaces = macOS Spaces -------------------------------------------
# Rift only tiles inside each Space; macOS switches Spaces (with its slide).
# Create Desktops 2-10 yourself: Mission Control -> "+" at the top.

# Keep Spaces in a fixed order (don't reorder by most recent use)
defaults write com.apple.dock mru-spaces -bool false

# Option+1..0 -> "Switch to Desktop 1..10" (symbolic hotkeys 118-127).
# parameters = (ASCII char, key code, modifier mask); 524288 = Option.
i=0
for pair in "49 18" "50 19" "51 20" "52 21" "53 23" "54 22" "55 26" "56 28" "57 25" "48 29"; do
  set -- $pair
  defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add $((118 + i)) \
    "<dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key><array><integer>$1</integer><integer>$2</integer><integer>524288</integer></array><key>type</key><string>standard</string></dict></dict>"
  i=$((i + 1))
done

# --- Trackpad --------------------------------------------------------------
# 3 (or 4) fingers left/right: switch Spaces; 3 (or 4) fingers up: Mission Control
for d in com.apple.AppleMultitouchTrackpad com.apple.driver.AppleBluetoothMultitouch.trackpad; do
  defaults write "$d" TrackpadThreeFingerHorizSwipeGesture -int 2
  defaults write "$d" TrackpadFourFingerHorizSwipeGesture -int 2
  defaults write "$d" TrackpadThreeFingerVertSwipeGesture -int 2
  defaults write "$d" TrackpadFourFingerVertSwipeGesture -int 2
done
defaults -currentHost write -g com.apple.trackpad.threeFingerHorizSwipeGesture -int 2
defaults -currentHost write -g com.apple.trackpad.fourFingerHorizSwipeGesture -int 2
defaults -currentHost write -g com.apple.trackpad.threeFingerVertSwipeGesture -int 2
defaults -currentHost write -g com.apple.trackpad.fourFingerVertSwipeGesture -int 2

# --- Apply -----------------------------------------------------------------
/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings -u 2>/dev/null || true
killall Dock 2>/dev/null || true

# Caps Lock -> Escape is handled by mac/Library/LaunchAgents/local.capslock-to-escape.plist
echo "Done. Log out and back in to pick up the shortcuts and gestures."
