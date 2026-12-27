#!/bin/bash
# Build libPlogFlip19.dylib: Flip18 + dump decrypted Lua scripts via LuaLoader.LoadLuaFileSync
# (same as Flip18, plus: when the dialog shows, call LuaLoader.LoadLuaFileSync on
#  382 login/dialog-related lua paths, grep 过期/重新登录/超时, write hits to Documents/luadump)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP19=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip19.dylib \
  -o libPlogFlip19.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip19.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip19.dylib
