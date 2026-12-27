#!/bin/bash
# Build libPlogFlip23.dylib: quiet build - only osType force + UIEvent 449 mute
#  things we actually need: keep osType=1 and set the 449 listener list _size to 0)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP23=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip23.dylib \
  -o libPlogFlip23.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip23.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip23.dylib
