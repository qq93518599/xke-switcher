#!/bin/bash
# Build libPlogFlip15.dylib: Flip14 + enumerate all open UI views via UIWindowManager
# (UIWindowManager.m_Views dictionary walk, viewname+show flag,
#  plus Flip14 navigation stack and game log tail)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP15=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip15.dylib \
  -o libPlogFlip15.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip15.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip15.dylib
