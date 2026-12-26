#!/bin/bash
# Build libPlogFlip3.dylib: Flip2 (flip osType during login, restore iOS after) + inbound capture
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP3=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip3.dylib \
  -o libPlogFlip3.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip3.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip3.dylib