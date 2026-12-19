#!/bin/zsh
# Builds Quire.app into ./build. Pass --install to copy it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Quire"

APP=build/Quire.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Quire"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Resources/AppIcon.icon is an Icon Composer document; actool (from Xcode) turns it into
# Assets.car (Liquid Glass, dark and tinted looks) plus a flat AppIcon.icns.
ICON=build/icon
if [[ ! -f $ICON/Assets.car || ! -f $ICON/AppIcon.icns || -n "$(find Resources/AppIcon.icon -newer $ICON/Assets.car)" ]]; then
  rm -rf "$ICON"
  mkdir -p "$ICON"
  xcrun actool Resources/AppIcon.icon --compile "$ICON" --app-icon AppIcon \
    --platform macosx --target-device mac --minimum-deployment-target 26.0 \
    --output-partial-info-plist "$ICON/partial.plist" --errors --warnings
fi
cp "$ICON/Assets.car" "$ICON/AppIcon.icns" "$APP/Contents/Resources/"

codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/Quire.app
  cp -R "$APP" ~/Applications/
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ~/Applications/Quire.app
  echo "Installed to ~/Applications/Quire.app"
fi
