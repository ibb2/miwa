#!/bin/bash
set -eu
case "$2" in v2|desktop|v3) ;; *) exit 2 ;; esac
dir=$(mktemp -d)
app="$dir/Miwa.app"
ditto "$1" "$app"
plutil -replace CFBundleIdentifier -string "local.miwa.bench.$2" "$app/Contents/Info.plist"
cat > "$dir/isolated.plist" <<'PLIST'
<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>
PLIST
codesign --force --sign - --entitlements "$dir/isolated.plist" "$app"
xcrun swiftc -O "$(dirname "$0")/launch.swift" -o "$dir/launch"
"$dir/launch" "$app" "${3:-10}"
