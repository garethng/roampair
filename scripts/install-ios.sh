#!/bin/sh
set -eu

if [ "$#" -ne 1 ]; then
  echo "usage: $0 <CoreDevice identifier>" >&2
  exit 1
fi

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
device_id=$1
xcode_app=${XCODE_APP:-}
derived_data=${DERIVED_DATA:-$root/DerivedData}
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

: "${ROAMPAIR_DEVICE:=primary-iphone}"
: "${ROAMPAIR_BUNDLE_ID:?ROAMPAIR_BUNDLE_ID is required}"
: "${ROAMPAIR_DEVELOPMENT_TEAM:?ROAMPAIR_DEVELOPMENT_TEAM is required}"

cd "$root/apple/ios"
xcodegen generate
xcodebuild \
  -project RoamPair.xcodeproj \
  -scheme RoamPair \
  -destination "id=$device_id" \
  -derivedDataPath "$derived_data" \
  -allowProvisioningUpdates \
  "ROAMPAIR_DEFAULT_RELAY_URL=" \
  "ROAMPAIR_DEFAULT_TOKEN=" \
  "ROAMPAIR_DEFAULT_DEVICE_ID=$ROAMPAIR_DEVICE" \
  "ROAMPAIR_BUNDLE_ID=$ROAMPAIR_BUNDLE_ID" \
  "DEVELOPMENT_TEAM=$ROAMPAIR_DEVELOPMENT_TEAM" \
  build

app="$derived_data/Build/Products/Debug-iphoneos/RoamPair.app"
xcrun devicectl device install app --device "$device_id" "$app"
