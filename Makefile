XCODE_DEVELOPER_DIR ?= $(firstword $(wildcard /Applications/Xcode.app/Contents/Developer /Applications/Xcode-*.app/Contents/Developer))

.PHONY: test test-bridge test-netstack build-bridge build-netstack-ios generate-ios build-relay

test:
	./scripts/test.sh

test-bridge:
	cd server && go test ./...
	cd apple && DEVELOPER_DIR="$(XCODE_DEVELOPER_DIR)" swift test

test-netstack:
	cd experiments/gvisor-netstack && go test -race ./... && go vet ./...

build-bridge:
	cd apple && DEVELOPER_DIR="$(XCODE_DEVELOPER_DIR)" swift build -c release --product roampair-mac

build-netstack-ios:
	./scripts/build-netstack-ios.sh

generate-ios:
	cd apple/ios && xcodegen generate

build-relay:
	cd server && go build ./cmd/roampair-relay
