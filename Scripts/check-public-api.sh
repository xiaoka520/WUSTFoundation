#!/bin/bash
# Compare the working tree to the SDK revision before the current series of changes.
# Pass a tag or commit explicitly when reviewing a release.
set -euo pipefail
cd "$(dirname "$0")/.."
baseline=$(git rev-parse --verify --end-of-options "${1:-ff0d1cba7e4cf56dfb58c4d606a1c2590c865cfd}^{commit}")
echo "Checking WUSTFoundation against $baseline"
swift package diagnose-api-breaking-changes "$baseline" --targets WUSTFoundation
