#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
APP="$PWD/TokenBar.app"
P="$APP/Contents"
mkdir -p "$P/MacOS" "$P/Resources"
if [[ ! -f Assets/TokenBar.icns || Assets/TokenBar.png -nt Assets/TokenBar.icns ]]; then ./script/make_icon.sh; fi
cp Assets/TokenBar.icns "$P/Resources/"
cp Info.plist "$P/"
cp meter.py "$P/Resources/"
/usr/bin/python3 -I "$P/Resources/meter.py"
/usr/bin/swiftc -module-cache-path "$TMPDIR/TokenBarCache" -swift-version 5 -O main.swift -o "$P/MacOS/TokenBar"
/usr/bin/codesign --force --sign - "$APP"
/usr/bin/codesign --verify --strict "$APP"
if [[ "$*" != "--build" ]]; then open "$APP"; fi
