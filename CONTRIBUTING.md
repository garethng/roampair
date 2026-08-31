# Contributing to RoamPair

Thank you for helping improve RoamPair. Focused bug reports and pull requests
are welcome.

## Before opening an issue

- Search existing issues first.
- Confirm the relay, overlay IPv6 path, RemotePairing listener, and installer
  session separately.
- Remove tokens, pairing records, device identifiers, signing identities, and
  private domain names from logs.
- Include macOS, iOS, Xcode, Go, and Swift versions when relevant.
- State whether the failure occurred on Wi-Fi, after roaming, or during a cold
  start on cellular data.

## Development setup

```sh
make test-bridge
make test-netstack
make generate-ios
```

Run `make test` before submitting changes to RemotePairing, RSD, installation,
or the downstream `go-ios` patch. Real-device claims must include the observed
route, listener port, session state, and final InstallationProxy result. A
successful build alone is not sufficient evidence.

## Pull requests

- Keep changes narrow and explain the user-visible behavior.
- Add tests for protocol framing, queue behavior, state transitions, or install
  lifecycle changes.
- Update the README or architecture document when a boundary changes.
- Do not commit generated Xcode projects, XCFrameworks, build output, tokens,
  pairing records, profiles, or signing credentials.
- Preserve the distinction between an Xcode build, app transfer, installation,
  and post-install verification.

By contributing, you agree that your contribution is licensed under the MIT
License in this repository.
