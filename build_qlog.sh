#!/bin/bash
# 独立构建登录回调探针：产出 libQLog.dylib（不改动原有 build.sh / Tweak.m）
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -framework Foundation -framework UIKit \
  -install_name @rpath/libQLog.dylib \
  -o libQLog.dylib TweakLoginLog.m

if command -v ldid >/dev/null 2>&1; then
  ldid -S libQLog.dylib
  echo "[OK] 已 ldid 签名"
else
  echo "[提示] 未装 ldid，产物未签名（注入器一般会自动签名）"
fi
ls -lh libQLog.dylib
