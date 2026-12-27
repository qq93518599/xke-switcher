#!/bin/bash
# Build libPlogFlip5.dylib: keep osType=1 the whole time (never restore to iOS)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP5=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip5.dylib \
  -o libPlogFlip5.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip5.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip5.dylib
