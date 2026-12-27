#!/bin/bash
# Build libPlogFlip10.dylib: fixed 50ms timer + osType keep Android + UserSave LAST_PLATFORMTYPE -> 102
# (drops the unverified NetworkManager/LoginModule slot reads that made Flip9 crash at launch)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP10=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip10.dylib \
  -o libPlogFlip10.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip10.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip10.dylib
