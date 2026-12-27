#!/bin/bash
# Build libPlogFlip9.dylib: Flip8 + fix the 50ms timer (ARC kept local dispatch_source alive)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP9=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip9.dylib \
  -o libPlogFlip9.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip9.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip9.dylib
