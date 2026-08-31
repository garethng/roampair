# RoamPair Architecture

## System boundaries

RoamPair separates packet reachability from Apple device operations:

| Process | Trust and ownership boundary |
| --- | --- |
| Relay server | Authenticates a shared token and forwards opaque binary frames between one Mac and one iOS peer per device ID. |
| iOS Packet Tunnel | Owns the iPhone overlay address, discovers the local RemotePairing listener, and injects received IPv6 packets through `NEPacketTunnelFlow`. |
| macOS bridge | Owns the Mac overlay address on a `utun` interface and exchanges packet batches with the relay. |
| Installer daemon | Owns the pairing record, RemotePairing/TLS-PSK session, RSD connection, and serialized install operations. |
| CLI | Validates input, talks to the owner-only daemon socket, and emits newline-delimited JSON. |

The relay never receives pairing records or app bundles as application-level
objects. It sees only encrypted WebSocket traffic containing RoamPair frames.
Xcode remains the only build and signing authority.

## QR bootstrap

`roampair-mac setup` generates the long-lived 256-bit relay token and persists
the Mac configuration with owner-only permissions. The operator copies the
token into the relay environment; no Mac environment file is required. At
startup, the Mac bridge encodes the relay URL, token, device ID, and bootstrap
schema version in a `roampair://join/` QR payload. The iOS app validates the
payload, stores the configuration locally, and starts its Packet Tunnel
Provider.

The QR code is configuration transport, not Apple pairing. It never contains
the RemotePairing record or Apple private keys. Anyone who can photograph it
can join the relay until the shared token is rotated, so display it only in a
trusted environment.

## Network path

The Mac uses `fd42:6462:7269::1/64`; the iPhone uses
`fd42:6462:7269::2/64`. Both peers preserve IP packet boundaries in WebSocket
messages. Packet batches are length-prefixed and bounded to 64 KiB. Compressible
batches use LZFSE; incompressible batches remain uncompressed. A receiver ACK
window applies backpressure directly to `utun` reads instead of accumulating an
unbounded software queue.

Each frame carries a wrapping transport sequence number. Both Apple peers
report bytes, frames, send latency, reconnects, and sequence gaps. The relay
logs forwards slower than two seconds and closes both peers after a failed
forward rather than silently continuing after packet loss.

The current iOS path uses Packet Tunnel kernel injection. The earlier gVisor
TCP-forwarding prototype is isolated under `experiments/gvisor-netstack/` and
is not linked into the shipping app.

## Session lifecycle

```text
overlay down
    -> relay peers connected
    -> IPv6 reachable
    -> waiting for iOS RemotePairing listener
    -> TLS-PSK and RSD connecting
    -> active
    -> installing (serialized)
```

An outer WSS reconnect can occur when iOS changes physical networks. The goal
is to preserve stable overlay addresses and the authenticated Apple session.
If iOS closes RemotePairing or invalidates the inner session, the phone must
join Wi-Fi so the listener can be discovered and warmed again.

An InstallationProxy, ZipConduit, or RSD request failure does not
automatically discard an otherwise warm outer session. Only loss of the
RemotePairing packet pump releases that generation.

## Installation path

The daemon validates that the requested path is an existing, signed `.app`
bundle. ZipConduit reports uploaded bytes, total bytes, percentage, and
effective MiB/s. InstallationProxy then performs the install and reads the
bundle list back. The CLI reports success only when the requested bundle ID is
present in that readback.

Install status is also published to the iOS Packet Tunnel over a small overlay
UDP status channel. The app displays package name, version, build number,
stage, progress, and throughput. This channel is informational and does not
control installation.

The daemon also publishes a two-second bridge heartbeat over overlay UDP. It
contains the RemotePairing state, error code, generation, session-loss count,
and install count. The iOS app combines this heartbeat with the current network
path to show an actionable Wi-Fi warmup prompt only when the Mac reports
`waiting_for_listener` with `remote_pairing_cold`.

## Security model

- WSS protects relay traffic in transit.
- A shared bearer token gates relay admission.
- Pairing records and profiles must be owner-only regular files.
- Private pairing material stays on the Mac and is never copied to the relay.
- The RSD identifier must match the configured RemotePairing identifier.
- The daemon accepts commands only through a profile-scoped Unix socket.

This model is intended for one developer and trusted infrastructure. It does
not provide peer public keys, replay protection above TLS, per-device ACLs,
multi-user isolation, direct UDP traversal, or relay federation.

## Upstream boundary

RemotePairing and RSD behavior is based on `danielpaulus/go-ios` commit
`3ebc297691a9e364772aef027744ebc0c49421a5`. Repository-owned changes are kept
in `patches/link-core-roampair.patch` and verified by `scripts/test.sh`.

The original
[`xcode-deploy-link-deploy-beyond-local-network`](https://github.com/zjz-connect/xcode-deploy-link-deploy-beyond-local-network)
repository is the design and code baseline. RoamPair changes the reachability
layer, branding, profile schema, diagnostics, and install-progress reporting.
