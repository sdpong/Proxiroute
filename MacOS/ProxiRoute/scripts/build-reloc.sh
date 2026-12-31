#!/bin/bash

# Builds the Reloc2 relay (reloc-revived) as a universal macOS binary.
#
# The source is cloned from the pinned revision of
# https://github.com/Reukix/Reloc2 and built with the Go toolchain. Reloc2 is
# distributed under AGPL-3.0; see THIRD_PARTY_NOTICES before redistributing
# a package that carries this binary.
#
# Usage: build-reloc.sh [output path]
# Environment:
#   RELOC2_SRC  existing checkout to use instead of the cache directory
#   GO_BIN      go binary to use (default: go on PATH, then Homebrew)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${1:-$SCRIPT_DIR/../output/reloc-revived}"
SRC="${RELOC2_SRC:-$HOME/Library/Caches/ProxiRoute/reloc2-src}"
REPO="https://github.com/Reukix/Reloc2.git"
REVISION="362eb2b5589bd4301f3d82960da3610f519753eb"

GO_BIN="${GO_BIN:-}"
if [ -z "$GO_BIN" ]; then
    GO_BIN="$(command -v go || true)"
fi
if [ -z "$GO_BIN" ] && [ -x "/opt/homebrew/bin/go" ]; then
    GO_BIN="/opt/homebrew/bin/go"
fi
if [ -z "$GO_BIN" ] && [ -x "/usr/local/go/bin/go" ]; then
    GO_BIN="/usr/local/go/bin/go"
fi
if [ -z "$GO_BIN" ]; then
    echo "ERROR: Go 1.22+ is required to build the Reloc2 relay"
    exit 1
fi
echo "Using Go: $("$GO_BIN" version)"

if [ ! -d "$SRC/.git" ]; then
    echo "Cloning Reloc2 from $REPO..."
    mkdir -p "$(dirname "$SRC")"
    git clone "$REPO" "$SRC"
fi
# Make sure the pinned revision is in the local clone even when the default
# branch has moved on.
git -C "$SRC" fetch --depth 1 origin "$REVISION" >/dev/null 2>&1 || true
git -C "$SRC" checkout --detach "$REVISION"
echo "Reloc2 revision: $(git -C "$SRC" rev-parse HEAD)"

(cd "$SRC" && "$GO_BIN" test ./...)

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

(cd "$SRC" && \
    GOOS=darwin GOARCH=arm64 CGO_ENABLED=0 \
    "$GO_BIN" build -trimpath -ldflags="-s -w" -o "$TMP/reloc-arm64" .)
(cd "$SRC" && \
    GOOS=darwin GOARCH=amd64 CGO_ENABLED=0 \
    "$GO_BIN" build -trimpath -ldflags="-s -w" -o "$TMP/reloc-amd64" .)

mkdir -p "$(dirname "$OUT")"
lipo -create "$TMP/reloc-arm64" "$TMP/reloc-amd64" -output "$OUT"
chmod 755 "$OUT"
echo "Built $(basename "$OUT"): $(lipo -archs "$OUT")"
