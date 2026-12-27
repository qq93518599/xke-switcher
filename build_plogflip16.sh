#!/bin/bash
# Build libPlogFlip16.dylib: Flip15 + SystemDialog(2304) deep dive
# (find view 2304 in UIWindowManager.m_Views, dump C# class name via Il2CppClass.name,
#  LuaBind.ScriptPath, and object[] Args contents)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP16=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip16.dylib \
  -o libPlogFlip16.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip16.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip16.dylib
