#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-verify}"
CORPUS_DIR="${2:-/Users/heo/Desktop/文献/STEMI-CMR}"
BASELINE_DIR="${3:-regression/reflow_snapshots/baselines}"
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
BIN="$ROOT_DIR/regression/reflow_snapshots/.build/reflow_snapshots"

mkdir -p "$(dirname "$BIN")"
cd "$ROOT_DIR"

xcrun swiftc -framework PDFKit -framework CoreML \
  -o "$BIN" \
  PaperReader/Services/PDFReflowEngine.swift \
  PaperReader/Services/LayoutModel.swift \
  PaperReader/Services/PDFReflowEngineLayout.swift \
  regression/reflow_snapshots/main.swift

"$BIN" "$MODE" "$CORPUS_DIR" "$BASELINE_DIR"
