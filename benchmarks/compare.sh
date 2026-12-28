#!/bin/bash
# Compare all three releases in rotation. The input bundles stay untouched.
set -euo pipefail
if [[ $# != 3 ]]; then
  echo "usage: bash benchmarks/compare.sh EXACT2.app ORIGINAL.app OPTIMIZED.app" >&2
  exit 1
fi
root=$(mktemp -d)
key=$(uuidgen)
here=$(cd "$(dirname "$0")" && pwd)
xcrun swiftc -O "$here/launch.swift" -o "$root/launch"
echo '<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>' > "$root/sandbox.plist"
variants=(v2 before after)
for name in "${variants[@]}"; do
  app="$root/$name/Miwa.app"
  ditto "$1" "$app"
  shift
  plutil -replace CFBundleIdentifier -string "local.miwa.bench.$name.$key" "$app/Contents/Info.plist"
  codesign --force --sign - --entitlements "$root/sandbox.plist" "$app"
done
echo 'profile,variant,run,window_ms,cpu_2s_ms,cpu_2_to_5s_ms,footprint_5s_mib,resident_5s_mib'
for profile in empty populated; do
  if [[ $profile == populated ]]; then
    # Exact 2 uses the manifest ID for its database. Exact 3 uses the bundle ID.
    for name in "${variants[@]}"; do
      id="local.miwa.bench.$name.$key"
      folder="$id"
      if [[ $name == v2 ]]; then folder=com.ib.miwa; fi
      db="$HOME/Library/Containers/$id/Data/Library/Application Support/exact/$folder/data/miwa.db"
      [[ -f "$db" ]] || { echo "Missing $name benchmark database" >&2; exit 1; }
      sqlite3 -bail "$db" < "$here/sample.sql"
    done
  fi
  for ((round=0; round<=9; round++)); do
    for ((i=0; i<3; i++)); do
      name=${variants[$(((round+i)%3))]}
      "$root/launch" "$root/$name/Miwa.app" 0 | awk -F, -v tag="$profile,$name,$round" 'NR==2 {sub(/^0,/,tag ",");print}'
    done
  done
done
