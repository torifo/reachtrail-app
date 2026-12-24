#!/usr/bin/env bash
# Copies the project to a neutral folder and prints it. Flutter writes the path it builds in into the app, and a
# path under a home folder carries the developer's name into every download.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
WORK_DIR=/private/tmp/reachtrail-build

mkdir -p "$WORK_DIR"
chmod 700 "$WORK_DIR"
rsync -a --delete \
  --exclude .git --exclude .claude --exclude /build --exclude .dart_tool --exclude /release \
  --exclude /android/key.properties --exclude /android/.gradle --exclude /macos/Pods --exclude ephemeral --exclude .env \
  "$ROOT_DIR/" "$WORK_DIR/"
echo "$WORK_DIR"
