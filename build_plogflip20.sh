#!/bin/bash
# Build libPlogFlip20.dylib: Flip19 + scan ALL 3988 lua paths, base64 the strong hits into the log
# (same as Flip19, plus: scan all 3988 lua paths; a hit containing 登录过期/请重新登录
#  writes the whole script as ### LUAB64 chunks into the log for offline decode)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP20=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip20.dylib \
  -o libPlogFlip20.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip20.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip20.dylib
