#!/usr/bin/env bash
#
# Builds libsqlite3.so for HarmonyOS (arm64) from the SQLite amalgamation.
#
#   OHOS_SDK=/path/to/ohos-sdk ./scripts/ohos/build_sqlite_ohos.sh [version]
#
# The HAP ships it next to the other libraries (CMake copies it), because nothing in the Flutter
# ecosystem provides SQLite for ohos: package:sqlite3 would load the system one, and there is none.
# drift_db then opens it in-process (see lib/core/db/sqlite_ohos.dart).

set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
OUT_DIR=${OUT_DIR:-$ROOT/ohos/entry/src/main/cpp/third_party}
VERSION=${1:-3510000}          # the amalgamation release, e.g. 3510000 = 3.51.0

die() { echo "error: $*" >&2; exit 1; }

[[ -n ${OHOS_SDK:-} ]] || die "set OHOS_SDK to the OpenHarmony/HarmonyOS SDK root"

NATIVE=""
for candidate in "$OHOS_SDK/native" "$OHOS_SDK/linux/native" \
                 "$OHOS_SDK/default/openharmony/native" "$OHOS_SDK/default/hms/native"; do
  if [[ -x "$candidate/llvm/bin/clang" ]]; then NATIVE=$candidate; break; fi
done
[[ -n $NATIVE ]] || die "no OHOS native SDK under $OHOS_SDK"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The year in the URL is the release year, which the version number does not carry: try the recent
# ones until sqlite.org has it.
for year in 2026 2025 2024 2023; do
  url="https://www.sqlite.org/$year/sqlite-amalgamation-$VERSION.zip"
  echo "trying $url"
  if curl -fsSL -o "$work/sqlite.zip" "$url" 2>/dev/null; then break; fi
done
[[ -s "$work/sqlite.zip" ]] || die "no amalgamation $VERSION on sqlite.org (pass the version as the first argument)"
unzip -q "$work/sqlite.zip" -d "$work"

src=$(find "$work" -name sqlite3.c -print -quit)
[[ -n $src ]] || die "no sqlite3.c in the archive"

mkdir -p "$OUT_DIR"
"$NATIVE/llvm/bin/clang" \
  --target=aarch64-linux-ohos --sysroot="$NATIVE/sysroot" -D__MUSL__=1 \
  -O2 -fPIC -shared \
  -DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_RTREE -DSQLITE_ENABLE_COLUMN_METADATA -DSQLITE_THREADSAFE=1 \
  "$src" -o "$OUT_DIR/libsqlite3.so"

echo "built $(du -h "$OUT_DIR/libsqlite3.so" | cut -f1) $OUT_DIR/libsqlite3.so"
"$NATIVE/llvm/bin/llvm-readelf" -h "$OUT_DIR/libsqlite3.so" | grep -E 'Class|Machine|Type'
