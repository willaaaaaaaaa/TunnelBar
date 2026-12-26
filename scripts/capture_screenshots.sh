#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
OUTPUT_DIR="${1:-$PROJECT_DIR/assets/screenshots}"

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'EOF'
Usage: ./scripts/capture_screenshots.sh [output_dir]

Render sanitized Retina UI screenshots (hero*.png, popover*.png, popover-dark*.png, settings*.png, and diagnostics*.png)
from synthetic example.com tunnel fixtures without reading ~/.tunnelbar/config.json or spawning SSH.
EOF
    exit 0
fi

cd "$PROJECT_DIR"
mkdir -p "$OUTPUT_DIR"
TUNNELBAR_CAPTURE_SCREENSHOTS_DIR="$OUTPUT_DIR" swift test --filter UIScreenshotSnapshotTests
echo "Screenshots written to $OUTPUT_DIR"
