#!/usr/bin/env bash
# ==============================================================================
# run.sh - Build and restart Purah.app
# ==============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
cd "$REPO_ROOT"

echo "🔄 Restarting Purah..."
if pgrep -x Purah >/dev/null 2>&1; then
    osascript -e 'tell application id "com.rheatin.purah" to quit' 2>/dev/null || true
    for _ in $(seq 1 30); do
        pgrep -x Purah >/dev/null 2>&1 || break
        sleep 0.1
    done
    if pgrep -x Purah >/dev/null 2>&1; then
        pkill -x Purah 2>/dev/null || true
        sleep 0.5
    fi
fi

./build.sh --open "$@"
