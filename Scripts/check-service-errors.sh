#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
host="$(dirname "$(xcrun -f swift)")/../lib/swift/host"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun swiftc -I "$host" -L "$host" -Xlinker -rpath -Xlinker "$host" Scripts/check-service-errors.swift -o "$work/audit"
find Sources/WUSTFoundation -name '*.swift' -print0 | xargs -0 "$work/audit"
