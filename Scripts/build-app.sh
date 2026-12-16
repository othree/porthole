#!/bin/zsh
# Builds build/Porthole.app from the Swift package and signs it for this Mac.
#   Scripts/build-app.sh          build only
#   Scripts/build-app.sh --run    build, then quit any running copy and launch the new one.
#                                 If the app is installed in /Applications, that copy is updated and launched.
#   Scripts/build-app.sh --install  build, put the app in /Applications, and launch it from there
set -euo pipefail

cd "${0:A:h}/.."
swift build -c release --product Porthole

app=build/Porthole.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Porthole "$app/Contents/MacOS/Porthole"
cp Resources/Info.plist "$app/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$app/Contents/Info.plist"
fi

# Translations: Localizable.strings and InfoPlist.strings for each language.
cp -R Resources/*.lproj "$app/Contents/Resources/"

# Optional custom menu bar icon, made by Scripts/make-tray-icon.swift.
for icon in Resources/TrayIcon.png Resources/TrayIcon@2x.png; do
  [[ -f $icon ]] && cp $icon "$app/Contents/Resources/"
done

# Ad-hoc signature: enough to run on this Mac, not for distribution.
codesign --force --sign - "$app"
echo "Built $app"

installed=/Applications/Porthole.app
if [[ "${1:-}" == "--run" || "${1:-}" == "--install" ]]; then
  # Wait for the old copy to finish quitting, or macOS refuses to launch the new one.
  pkill -x Porthole 2>/dev/null || true
  while pgrep -x Porthole >/dev/null; do sleep 0.2; done
  if [[ "$1" == "--install" || -d $installed ]]; then
    # Replace the contents in place, so the installed app keeps its identity.
    mkdir -p "$installed"
    rsync -a --delete "$app/" "$installed/"
    echo "Updated $installed"
    open "$installed"
  else
    open "$app"
  fi
fi
