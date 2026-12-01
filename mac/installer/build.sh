#!/bin/zsh
# Builds Unhollowed.app (Unhollowed.m, plain AppKit): the one-window installer and launcher.
#   mac/installer/build.sh [<folder the .app goes into>]      default: the checkout's folder, next to mac/
# Needs only Apple's command-line tools. Ad-hoc signed; holds nothing from the game (the icon is drawn by the app).
# Kept in the checkout it installs there; copied anywhere else it downloads the port's tools first
# (into ~/Library/Application Support/Unhollowed/src). README.md here has the details.
set -e
here=${0:A:h}
root=${here:h:h}
dest=${1:-$root}
app="$dest/Unhollowed.app"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
c="$tmp/Unhollowed.app/Contents"
mkdir -p "$c/MacOS" "$c/Resources"
xcrun clang -fobjc-arc -O2 -Wall -Wno-deprecated-declarations -arch arm64 -mmacosx-version-min=12.0 \
    -framework Cocoa "$here/Unhollowed.m" -o "$c/MacOS/Unhollowed"
# the icon the app draws, as an .icns for Finder and the Dock
if "$c/MacOS/Unhollowed" --iconset "$tmp/icon.iconset" && iconutil -c icns "$tmp/icon.iconset" -o "$c/Resources/icon.icns"; then :
else print -r -- "  (no icon file: iconutil failed; the app still draws its icon when it runs)"; fi
version=
[ -f "$root/VERSION" ] && version=$(tr -d ' \n\r' < "$root/VERSION")
version=${${version#v}:-0}
cat > "$c/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Unhollowed</string>
    <key>CFBundleDisplayName</key><string>Unhollowed</string>
    <key>CFBundleIdentifier</key><string>io.github.timboat.unhollowed</string>
    <key>CFBundleExecutable</key><string>Unhollowed</string>
    <key>CFBundleIconFile</key><string>icon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>LSMinimumSystemVersion</key><string>12.0</string>
    <key>LSArchitecturePriority</key><array><string>arm64</string></array>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHumanReadableCopyright</key><string>Unhollowed: Dark Souls PS3 Recomp, a native port of Dark Souls by static recompilation. Bring your own disc.</string>
</dict>
</plist>
EOF
codesign --force --sign - "$tmp/Unhollowed.app" >/dev/null 2>&1 || print -r -- "  (not signed: codesign failed; the app still runs from this folder)"
mkdir -p "$dest"
rm -rf "$app"
mv "$tmp/Unhollowed.app" "$app"
print -r -- "  built: $app"
