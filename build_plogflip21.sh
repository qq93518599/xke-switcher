#!/bin/bash
# Build libPlogFlip21.dylib: Flip17 + inline-patch the MIDAS LoginExpired callbacks
# (same as Flip17, plus: patch AccountModule.OnMidasServerAPIError,
#  PlatformLogin.OnMidasErrorNeedRelogin and OnMidasLoginExpired to `ret`,
#  so the false "登录过期，请重新登录" dialog never fires)
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP21=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip21.dylib \
  -o libPlogFlip21.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip21.dylib
  echo "[OK] signed with ldid"
else
  echo "[info] ldid not installed, unsigned"
fi
ls -lh libPlogFlip21.dylib
