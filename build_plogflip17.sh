#!/bin/bash
# Build libPlogFlip17.dylib: Flip16 + args decode fixes + game-log tail on dialog
# (same as Flip16, plus: unaligned C-string safe read, object[] deep dump,
#  Documents/logs tail dump when the dialog is shown)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP17=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip17.dylib \
  -o libPlogFlip17.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip17.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip17.dylib
