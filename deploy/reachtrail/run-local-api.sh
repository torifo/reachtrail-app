#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"

export SESSION_SECRET="${SESSION_SECRET:-$(openssl rand -hex 32)}"
cd "$ROOT_DIR/api"
dart run bin/server.dart
