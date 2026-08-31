#!/bin/sh
set -eu

if command -v pymobiledevice3 >/dev/null 2>&1; then
  pmd3="pymobiledevice3"
elif command -v uvx >/dev/null 2>&1; then
  pmd3="uvx --from pymobiledevice3 pymobiledevice3"
else
  echo "Install pymobiledevice3 or uv first." >&2
  exit 1
fi

pair_record=${ROAMPAIR_PAIR_RECORD:-}
if [ -z "$pair_record" ]; then
  echo "Keep the trusted iPhone connected by USB and unlocked."
  $pmd3 lockdown remotepairing --pair
  pair_record=$(ls -t "$HOME"/.pymobiledevice3/remote_*.plist 2>/dev/null | head -1)
fi

if [ ! -f "$pair_record" ]; then
  echo "RemotePairing record not found: $pair_record" >&2
  exit 1
fi

python3 - "$pair_record" <<'PY'
import pathlib
import platform
import plistlib
import sys
import uuid

path = pathlib.Path(sys.argv[1])
record = plistlib.loads(path.read_bytes())
record.setdefault(
    "host_identifier",
    str(uuid.uuid3(uuid.NAMESPACE_DNS, platform.node())).upper(),
)
record.setdefault("host_alt_irk", bytes.fromhex("e9e82dc06a49796b566f540019b1c77b"))
path.write_bytes(plistlib.dumps(record))
PY
chmod 600 "$pair_record"
echo "RemotePairing record ready: $pair_record"
