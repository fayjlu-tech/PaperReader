#!/usr/bin/env bash
# Golden-snapshot regression harness for the Layer-3 assembly prototype.
#
# Guards the heron-pipeline output (`*__layout_model.txt`) the same way
# regression/reflow_snapshots/ guards production reflow() — but on the OTHER
# code path (heron regions from layout_boxes*.json + PDFReflowEngine.extractRows
# routing in diag_assemble/main.swift). This is what backs the "no regression"
# claim in RESULTS.md's 第四轮: record once, verify after any change to
# main.swift or PDFReflowEngine.swift.
#
# It intentionally snapshots ONLY *__layout_model.txt. The *__geometry_engine.txt
# side is just production reflow() and is already covered (on high-signal pages)
# by regression/reflow_snapshots/.
#
# Usage:
#   diag_assemble/snapshot.sh record   # regenerate golden snapshots (only after
#                                       # manually confirming a diff is intended)
#   diag_assemble/snapshot.sh verify   # default: regenerate + diff vs golden
#
# Prereqs: layout_boxes.json / layout_boxes_fai.json already dumped (see
# RESULTS.md 复现 step ②), and the two corpora present under ~/Desktop/文献/.
set -euo pipefail

MODE="${1:-verify}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

BIN="$(mktemp -d)/diag_assemble_bin"
SNAP_ROOT="diag_assemble/snapshots"

# label | corpus dir | layout boxes json
CORPORA=(
  "stemi|/Users/heo/Desktop/文献/STEMI-CMR|diag_layout/layout_boxes.json"
  "fai|/Users/heo/Desktop/文献/FAI|diag_layout/layout_boxes_fai.json"
)

echo "[build] compiling diag_assemble ..."
xcrun swiftc -O -framework PDFKit -framework CoreML -o "$BIN" \
  PaperReader/Services/PDFReflowEngine.swift \
  PaperReader/Services/LayoutModel.swift \
  PaperReader/Services/PDFReflowEngineLayout.swift \
  diag_assemble/main.swift

failures=0
total=0
for entry in "${CORPORA[@]}"; do
  IFS='|' read -r label corpus json <<< "$entry"
  if [[ ! -d "$corpus" ]]; then
    echo "[skip] $label: corpus dir not found: $corpus"
    continue
  fi
  if [[ ! -f "$json" ]]; then
    echo "[skip] $label: layout boxes json not found: $json (dump it first, see RESULTS.md)"
    continue
  fi

  tmp_out="$(mktemp -d)"
  "$BIN" "$corpus" "$json" "$tmp_out" >/dev/null
  snap_dir="$SNAP_ROOT/$label"

  case "$MODE" in
    record)
      rm -rf "$snap_dir"; mkdir -p "$snap_dir"
      cp "$tmp_out"/*__layout_model.txt "$snap_dir"/ 2>/dev/null || true
      n=$(ls "$snap_dir"/*__layout_model.txt 2>/dev/null | wc -l | tr -d ' ')
      echo "[record] $label: wrote $n snapshot(s) -> $snap_dir"
      ;;
    verify)
      if [[ ! -d "$snap_dir" ]]; then
        echo "[missing] $label: no golden snapshots at $snap_dir (run: $0 record)"
        failures=$((failures + 1))
        continue
      fi
      for actual in "$tmp_out"/*__layout_model.txt; do
        base="$(basename "$actual")"
        golden="$snap_dir/$base"
        total=$((total + 1))
        if [[ ! -f "$golden" ]]; then
          echo "[new] $label/$base (no golden; run record to add)"
          failures=$((failures + 1))
        elif diff -q "$golden" "$actual" >/dev/null; then
          echo "[ok] $label/$base"
        else
          echo "[diff] $label/$base"
          diff -u "$golden" "$actual" || true
          failures=$((failures + 1))
        fi
      done
      ;;
    *)
      echo "usage: $0 [record|verify]" >&2
      exit 2
      ;;
  esac
  rm -rf "$tmp_out"
done

if [[ "$MODE" == "verify" ]]; then
  if [[ "$failures" -gt 0 ]]; then
    echo "[result] FAILED: $failures case(s) of $total"
    exit 1
  fi
  echo "[result] OK: $total case(s)"
fi
