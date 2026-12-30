#!/bin/zsh
# Builds dist/Tokenmeter.app, signed with the local Apple Development certificate if there is one.
set -euo pipefail
cd "${0:A:h}/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
swift build -c release
bin="$(swift build -c release --show-bin-path)/Tokenmeter"
app=dist/Tokenmeter.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/"
cp Tools/Info.plist "$app/Contents/"
cp Tools/AppIcon.icns "$app/Contents/Resources/"
identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')
codesign --force --options runtime --sign "${identity:--}" "$app"
echo "Built $PWD/$app"
