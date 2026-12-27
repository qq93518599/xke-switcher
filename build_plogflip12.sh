#!/bin/bash
# Build libPlogFlip12.dylib: minimal safe variant = Flip5 (osType always 1) + fixed 50ms timer
# (does NOT touch UserSave, does NOT read LoginModule/NetworkManager)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP12=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip12.dylib \
  -o libPlogFlip12.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip12.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip12.dylib
