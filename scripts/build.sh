#!/usr/bin/env bash
# Build the HamClock WebAssembly client from upstream source plus this repo's patches.
#
#   scripts/build.sh [800x480|1600x960|2400x1440|3200x1920]
#
# Environment:
#   UPSTREAM_URL   upstream repo     (default https://github.com/openhamclock/hamclock.git)
#   UPSTREAM_REF   commit to patch   (default: the commit the patches were made against)
#   STRIP=1        strip debug info with wasm-opt (about 9.5 MB -> 1.7 MB)
#   JOBS           parallel make jobs (default: number of CPUs)
#
# Needs Emscripten on PATH (source emsdk_env.sh first), git, make and python3.
# Output: dist/<size>/  - serve it with:  python3 dist/<size>/devserver.py

set -euo pipefail

SIZE="${1:-800x480}"
UPSTREAM_URL="${UPSTREAM_URL:-https://github.com/openhamclock/hamclock.git}"
UPSTREAM_REF="${UPSTREAM_REF:-e4c1b62ef545ce80326b4546e23521177238186d}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/build/hamclock"
OUT="$ROOT/dist/$SIZE"
JOBS="${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}"

case "$SIZE" in
    800x480|1600x960|2400x1440|3200x1920) ;;
    *) echo "size must be 800x480, 1600x960, 2400x1440 or 3200x1920" >&2; exit 1 ;;
esac
command -v em++ >/dev/null || { echo "em++ not found: install emsdk and source emsdk_env.sh" >&2; exit 1; }

# STRIP=1 needs wasm-opt. emsdk_env.sh doesn't put it on PATH; ask Emscripten where Binaryen is.
# Checked now rather than after a long build.
if [ "${STRIP:-0}" = 1 ]; then
    WASM_OPT="$(command -v wasm-opt || true)"
    if [ -z "$WASM_OPT" ]; then
        WASM_OPT="$(em-config BINARYEN_ROOT 2>/dev/null)/bin/wasm-opt"
    fi
    [ -x "$WASM_OPT" ] || { echo "STRIP=1: wasm-opt not found (emsdk keeps it in upstream/bin)" >&2; exit 1; }
fi

# fresh upstream tree at the pinned commit, with the patch series applied
if [ ! -d "$SRC/.git" ]; then
    mkdir -p "$ROOT/build"
    git clone --quiet "$UPSTREAM_URL" "$SRC"
fi
git -C "$SRC" fetch --quiet origin
git -C "$SRC" checkout --quiet --force "$UPSTREAM_REF"
git -C "$SRC" clean --quiet -fdx -e ESPHamClock/.wasm-size -e '*.o' -e '*.a'
for p in "$ROOT"/patches/*.patch; do
    echo "applying $(basename "$p")"
    git -C "$SRC" apply "$p"
done

# objects from an earlier build are reused only if the patches and the compiler are unchanged:
# make doesn't track header changes, so a patch that changes a class layout would otherwise mix
# old and new objects, and objects from another Emscripten version may not link (or worse, may).
# Removing the size stamp makes the Makefile clean before building.
BUILD_SUM="$(cat "$ROOT"/patches/*.patch | cksum | tr -d ' ') $(emcc --version | sed -n 1p)"
if [ "$(cat "$ROOT/build/.patch-sum" 2>/dev/null)" != "$BUILD_SUM" ]; then
    rm -f "$SRC/ESPHamClock/.wasm-size"
    echo "$BUILD_SUM" > "$ROOT/build/.patch-sum"
fi

# the per-size target picks Emscripten's tools itself and copies the page and devserver.py
make -C "$SRC/ESPHamClock" -j"$JOBS" "hamclock-wasm-$SIZE"

# collect everything servable
rm -rf "$OUT"
mkdir -p "$OUT"
cp "$SRC/ESPHamClock/wasm-build/$SIZE"/* "$OUT"/
cp "$SRC"/wasm/launcher.py "$ROOT"/dist/

# the page, server and launcher come from patch 0012 (HamClock's wasm/ folder); web/ is the copy
# edited here, so say if the two have drifted apart
for f in index.html devserver.py launcher.py; do
    cmp -s "$ROOT/web/$f" "$SRC/wasm/$f" ||
        echo "NOTE: web/$f differs from wasm/$f in patch 0012; the build used patch 0012's" >&2
done
if [ "${STRIP:-0}" = 1 ]; then
    "$WASM_OPT" --enable-threads --enable-bulk-memory --enable-mutable-globals --enable-sign-ext \
        --strip-debug -O2 "$OUT/hamclock.wasm" -o "$OUT/hamclock.wasm"
fi

echo
echo "built $OUT:"
ls -l "$OUT"
echo
echo "run:  python3 $OUT/devserver.py   then open http://localhost:8000/"
echo "  or: python3 $ROOT/dist/launcher.py   to choose among the sizes built so far"
