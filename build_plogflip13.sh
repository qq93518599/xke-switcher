#!/bin/bash
# Build libPlogFlip13.dylib: Flip12 + LM6/LM13 monitoring (LoginModule/NetworkManager state + error codes)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP13=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip13.dylib \
  -o libPlogFlip13.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip13.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip13.dylib
