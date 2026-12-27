#!/bin/bash
# Build libPlogFlip6.dylib: Flip5 + read LoginModule/NetworkManager gate-login state + error code
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP6=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip6.dylib \
  -o libPlogFlip6.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip6.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip6.dylib
