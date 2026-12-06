#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
base_ref="${SILLAGE_PERF_BASE:-e58d596}"
swiftc_bin="${SILLAGE_PERF_SWIFTC:-$(command -v swiftc || true)}"
[[ -n "$swiftc_bin" ]] || { echo "swiftc est nécessaire." >&2; exit 1; }
output="${1:-$PWD/.cache/performance-comparison}"
mkdir -p "$output"
temporary="$(mktemp -d "${TMPDIR:-/tmp}/sillage-perf.XXXXXX")"
trap 'rm -rf "$temporary"' EXIT
mkdir -p "$temporary/baseline"
for source in Sources/SillageCore/*.swift; do
    history_path="$source"
    if git cat-file -e "$base_ref:apps/macos/$source" 2>/dev/null; then history_path="apps/macos/$source"; fi
    git show "$base_ref:$history_path" > "$temporary/baseline/$(basename "$source")"
done
"$swiftc_bin" -O -whole-module-optimization -parse-as-library -D PERF_BASELINE "$temporary/baseline/"*.swift tools/benchmark-core.swift -o "$temporary/core-before"
"$swiftc_bin" -O -whole-module-optimization -parse-as-library Sources/SillageCore/*.swift tools/benchmark-core.swift -o "$temporary/core-after"
"$swiftc_bin" -O -parse-as-library "$temporary/baseline/"*.swift tools/benchmark-system.swift -o "$temporary/system-before"
"$swiftc_bin" -O -parse-as-library Sources/SillageCore/*.swift tools/benchmark-system.swift -o "$temporary/system-after"
# Compile all variants before running either one. Measurements are sequential.
"$temporary/core-before" --repeat 3 --bulk > "$output/core-before.json"
"$temporary/core-after" --repeat 3 --bulk > "$output/core-after.json"
"$temporary/system-before" storage --legacy-history > "$output/storage-before.json"
"$temporary/system-after" storage > "$output/storage-after.json"
"$temporary/system-before" transport > "$output/transport-before.json"
"$temporary/system-after" transport > "$output/transport-after.json"
printf 'Rapports : %s (base %s)\n' "$output" "$base_ref"
