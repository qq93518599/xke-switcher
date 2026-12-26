#!/bin/bash
# Build libPlogFlip2.dylib (flip osType only during login, restore iOS after isLogin=1)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP2=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip2.dylib \
  -o libPlogFlip2.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip2.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip2.dylib