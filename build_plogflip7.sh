#!/bin/bash
# Build libPlogFlip7.dylib: keep osType=1 + force UserSave LAST_PLATFORMTYPE to 102 (AndroidQQ)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP7=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip7.dylib \
  -o libPlogFlip7.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip7.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip7.dylib
