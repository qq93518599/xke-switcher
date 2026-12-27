#!/bin/bash
# Build libPlogFlip22.dylib: Flip22 + data-only fix (mute UIEvent 449 listener list)
# (same as Flip22, plus: never touch __TEXT; instead set the _size of the
#  UIEventSystem listener List for UIEventType.OnMidasServerError(449) to 0)
# (same as Flip22, plus: never touch __TEXT; instead set the _size of the
#  UIEventSystem listener List for UIEventType.OnMidasServerError(449) to 0)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP22=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip22.dylib \
  -o libPlogFlip22.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip22.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip22.dylib
