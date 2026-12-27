#!/bin/bash
# Build libPlogFlip18.dylib: Flip17 + process memory scan for the dialog text
# (same as Flip17, plus: when SystemDialog shows, scan readable memory for
#  the UTF-8 bytes of 登录过期/登录超时/重新登录 and dump +/-0x120 bytes context)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP18=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip18.dylib \
  -o libPlogFlip18.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip18.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip18.dylib
