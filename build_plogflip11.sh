#!/bin/bash
# Build libPlogFlip11.dylib: Flip10 + fix IL2CPP arg (must pass Il2CppString*, not NSString*)
# + safety guards (UserSave instance & _properties) + one-shot UserSave dump
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP11=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip11.dylib \
  -o libPlogFlip11.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip11.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip11.dylib
