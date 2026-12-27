#!/bin/bash
# Build libPlogFlip14.dylib: Flip13 + read-only popup-source observation
# (UINavigationManager top/second view names+args via mach_vm_read_overwrite, PlatformLogin error fields,
#  and tail-following of the game's own Documents/logs)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP14=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip14.dylib \
  -o libPlogFlip14.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip14.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip14.dylib
