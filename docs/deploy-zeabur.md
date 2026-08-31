# Deploy on Zeabur

Create a service from this repository and set the root directory to
`server`. Zeabur will build `server/Dockerfile`.

First build and configure the Mac CLI. It generates and stores a long-lived
token itself:

```sh
swift build --package-path apple -c release --product roampair-mac
apple/.build/release/roampair-mac setup \
  wss://your-domain.example/v1/relay primary-iphone
```

Set the generated value as the required relay environment variable:

```text
ROAMPAIR_TOKEN=<the generated token>
```

`PORT` defaults to `8080`; Zeabur may inject it. Bind a public HTTPS domain and
use its WebSocket endpoint in both clients:

```text
wss://your-domain.example/v1/relay
```

The Mac CLI owns its local configuration. Do not create a `bridge.env` file and
do not manually copy configuration into the iOS app. `roampair-mac` renders a
QR code and the iOS app imports the versioned connection configuration by
scanning it. Use `roampair-mac token` to retrieve the stored relay token and
`roampair-mac rotate-token` only when intentionally rotating it.

Health check:

```sh
curl --fail https://your-domain.example/healthz
```

The internal `*.zeabur.internal` hostname is not reachable from an iPhone on
cellular. Use the public domain. WebSocket upgrade and long-lived connections
must remain enabled on the service.
