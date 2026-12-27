#!/bin/bash
# Build libPlogFlip8.dylib: Flip7 + always-log LAST_PLATFORMTYPE/UserSave + LoginModule/NetworkManager/ConfigConst watch
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP8=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip8.dylib \
  -o libPlogFlip8.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip8.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip8.dylib
