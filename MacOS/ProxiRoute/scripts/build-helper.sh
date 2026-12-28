#!/bin/bash
# build-helper.sh - build the helper of the gateway mode.
#
# The helper is a program of root: it loads the rules of the packet filter,
# it turns the forwarding of the machine on and off, and it asks the kernel
# where a redirected connection was going. It is a command line tool of its
# own and it is not part of the app bundle, so it is not built by the Xcode
# project either.
#
# It is built here, with swiftc, for two reasons:
#
#   - the app bundle is signed, and a second binary inside it would have to
#     be signed with it. A program of root that lives in
#     /Library/PrivilegedHelperTools does not have to be in the bundle.
#   - the helper needs a C file (the ioctl of the filter takes a pointer and
#     Swift cannot give one to it), and the C file and the Swift files are
#     put together more easily here than in the Xcode project.
#
# The result is a universal binary: the package is for every Mac, and a
# helper that only ran on the kind of Mac it was built on would be useless.
#
# Usage: build-helper.sh <output path>

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPER_DIR="$(cd "$SCRIPT_DIR/.." && pwd)/helper"
OUTPUT="${1:-$SCRIPT_DIR/../build/helper/proxiroute-helper}"

if [ ! -d "$HELPER_DIR" ]; then
    echo "Error: the sources of the helper are not at $HELPER_DIR"
    exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# The swift files of the helper.
#
# The language between the app and the helper is written once, in the app's
# own sources, and the helper uses the same file: a language that is written
# twice is a language with two meanings.
SWIFT_SOURCES=(
    "$HELPER_DIR/main.swift"
    "$HELPER_DIR/GatewayHelper.swift"
    # The room of the questions that are waiting for a worker: the accept loop
    # puts the connections in it and the workers take them out of it, and it
    # has a lock because both of them touch it.
    "$HELPER_DIR/GatewayTheRoomOfTheWaitingQuestions.swift"
    "$HELPER_DIR/GatewayFilter.swift"
    "$HELPER_DIR/GatewayAnchor.swift"
    "$HELPER_DIR/GatewayNetwork.swift"
    # The ipv6 Router Advertisement service: the pure packet and the raw
    # socket that sends it to the clients of the gateway.
    "$HELPER_DIR/../shared/IPv6RouterAdvertisement.swift"
    "$HELPER_DIR/GatewayRouterAdvertisement.swift"
    # The user-space IPv6 forwarder: the packet rewrite in Swift and the
    # utun/BPF sockets that carry the corrected copy to the gateway.
    "$HELPER_DIR/IPv4WebPacketRewriter.swift"
    "$HELPER_DIR/IPv6WebPacketRewriter.swift"
    "$HELPER_DIR/GatewayIPv6UserForwarder.swift"
    "$HELPER_DIR/DNSResolvers.swift"
    "$HELPER_DIR/GatewayRulesKeeper.swift"
    "$HELPER_DIR/GatewayRulesPlan.swift"
    "$HELPER_DIR/GatewayEnablePlan.swift"
    "$HELPER_DIR/GatewayPfWatch.swift"
    "$HELPER_DIR/GatewayPfFiles.swift"
    "$HELPER_DIR/GatewaySocket.swift"
    "$HELPER_DIR/../ProxiRoute/GatewayProtocol.swift"
    "$HELPER_DIR/../ProxiRoute/ToolRunner.swift"
    # The time that a socket waits is one rule for the app, for the extension
    # and for the helper: the helper gives its questions a deadline, and the
    # deadline goes through the same place as every other one.
    "$HELPER_DIR/../shared/SocketTimeout.swift"
    # WP05: the frozen access control contract the gateway policy and its
    # validation are written in. The credential reference is the one the
    # server half of the contract mentions, and the contract is one file.
    "$HELPER_DIR/../shared/AccessControlPolicy.swift"
    "$HELPER_DIR/../shared/CredentialRef.swift"
)

for source in "${SWIFT_SOURCES[@]}"; do
    if [ ! -f "$source" ]; then
        echo "Error: the source $source is not there"
        exit 1
    fi
done

# The C file is compiled for each architecture, and the object is linked into
# the binary of that architecture.
ARCHS="arm64 x86_64"
SLICES=()

for ARCH in $ARCHS; do
    echo "Building the helper for $ARCH..."

    clang \
        -c \
        -arch "$ARCH" \
        -mmacosx-version-min=11.0 \
        -Wall \
        -Wextra \
        -O2 \
        -o "$WORK/pfnatlook-$ARCH.o" \
        "$HELPER_DIR/pfnatlook.c"

    clang \
        -c \
        -arch "$ARCH" \
        -mmacosx-version-min=11.0 \
        -Wall \
        -Wextra \
        -O2 \
        -o "$WORK/ipv6forwarder_sys-$ARCH.o" \
        "$HELPER_DIR/ipv6forwarder_sys.c"

    swiftc \
        -O \
        -target "$ARCH-apple-macos11" \
        -Xcc -I"$HELPER_DIR" \
        -import-objc-header "$HELPER_DIR/pfnatlook.h" \
        -o "$WORK/helper-$ARCH" \
        "${SWIFT_SOURCES[@]}" \
        "$WORK/pfnatlook-$ARCH.o" \
        "$WORK/ipv6forwarder_sys-$ARCH.o"

    SLICES+=("$WORK/helper-$ARCH")
done

mkdir -p "$(dirname "$OUTPUT")"
lipo -create "${SLICES[@]}" -output "$OUTPUT"
chmod 755 "$OUTPUT"

echo "Helper built: $OUTPUT"
lipo -archs "$OUTPUT"
