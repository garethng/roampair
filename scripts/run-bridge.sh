#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
xcode_app=${XCODE_APP:-}
if [ -z "$xcode_app" ]; then
  for candidate in /Applications/Xcode.app /Applications/Xcode-*.app; do
    if [ -d "$candidate/Contents/Developer" ]; then
      xcode_app=$candidate
      break
    fi
  done
fi
if [ -d "$xcode_app/Contents/Developer" ]; then
  export DEVELOPER_DIR="$xcode_app/Contents/Developer"
fi

cd "$root/apple"
swift build -c release --product roampair-mac
sudo -v
sudo pkill -f '(^|/)\.build/release/roampair-mac$' 2>/dev/null || true
sudo .build/release/roampair-mac
