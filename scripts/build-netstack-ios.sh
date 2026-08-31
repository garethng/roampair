#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
module="$root/experiments/gvisor-netstack"
output="$root/experiments/gvisor-netstack/build"
gomobile_bin="${GOMOBILE:-$(go env GOPATH)/bin/gomobile}"
PATH="$(dirname "$gomobile_bin"):$PATH"
export PATH

if [ -z "${DEVELOPER_DIR:-}" ]; then
  for xcode in /Applications/Xcode.app /Applications/Xcode-*.app; do
    if [ -d "$xcode/Contents/Developer" ]; then
      DEVELOPER_DIR="$xcode/Contents/Developer"
      export DEVELOPER_DIR
      break
    fi
  done
fi

if [ ! -x "$gomobile_bin" ]; then
  echo "gomobile is missing; install it with: go install golang.org/x/mobile/cmd/gomobile@latest" >&2
  exit 1
fi

mkdir -p "$output"
cd "$module"
"$gomobile_bin" bind \
  -target=ios \
  -iosversion=17.0 \
  -o "$output/RoamPairNetstack.xcframework" \
  .

echo "built experimental framework at $output/RoamPairNetstack.xcframework"
