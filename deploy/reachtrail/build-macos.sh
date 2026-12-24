#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$("$SCRIPT_DIR/neutral-dir.sh")"

flutter build macos --release \
  --dart-define=PLACE_SEARCH_PROVIDER=yahoo \
  --dart-define=YAHOO_PROXY_BASE_URL=https://api.reachtrail.riumu.net/yahoo/localSearch \
  --dart-define=API_BASE_URL=https://api.reachtrail.riumu.net

"$SCRIPT_DIR/package-macos.sh" "$PWD/build/macos/Build/Products/Release/ReachTrail.app"
