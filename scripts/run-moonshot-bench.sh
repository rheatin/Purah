#!/usr/bin/env bash
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$REPO_ROOT"
echo "=== Machine ==="
uptime
echo "CPUs: $(sysctl -n hw.ncpu)"
echo "=== Release Benchmark (7 trials per path, warmup + output checksum) ==="
swift test -c release --disable-sandbox --filter MoonshotHotPathBenchmarkTests 2>&1 | grep -E "^(BENCH |✔|✘|Build complete)"
