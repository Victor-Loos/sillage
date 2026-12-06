#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
SILLAGE_PYTHON="${SILLAGE_PYTHON:-python3}"
"$SILLAGE_PYTHON" -m unittest discover -s engine/tests -v
"$SILLAGE_PYTHON" -m unittest discover -s apps/macos/Tests -v
"$SILLAGE_PYTHON" -m pytest tests/server -q
node --check apps/server/sillage_server/web/app.js
node --test tests/web/*.test.mjs
"$SILLAGE_PYTHON" tools/check-publication.py
if command -v swift >/dev/null 2>&1; then
    swift test --package-path apps/macos
else
    echo "Swift absent : tests Swift non exécutés ; validation native prévue sur macOS." >&2
fi
