#!/bin/bash
# Build libPlogFlip4.dylib: Flip3 + hold osType=1 until GS userInfo arrives
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP4=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip4.dylib \
  -o libPlogFlip4.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip4.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip4.dylib
