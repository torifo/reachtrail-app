#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

if [[ ! -f "${REPO_ROOT}/android/key.properties" ]]; then
  echo "android/key.properties is missing."
  exit 1
fi

cd "$("${SCRIPT_DIR}/neutral-dir.sh")"
# Linked rather than copied: it holds the signing passwords.
ln -sf "${REPO_ROOT}/android/key.properties" android/key.properties

flutter pub get
flutter build appbundle --release \
  --dart-define=PLACE_SEARCH_PROVIDER=yahoo \
  --dart-define=YAHOO_PROXY_BASE_URL=https://api.reachtrail.riumu.net/yahoo/localSearch \
  --dart-define=API_BASE_URL=https://api.reachtrail.riumu.net \
  "$@"

mkdir -p "${REPO_ROOT}/build/app/outputs/bundle/release"
cp build/app/outputs/bundle/release/app-release.aab "${REPO_ROOT}/build/app/outputs/bundle/release/"
echo "Created: ${REPO_ROOT}/build/app/outputs/bundle/release/app-release.aab"
