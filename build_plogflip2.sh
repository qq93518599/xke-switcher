#!/bin/bash
# 独立构建「osType 翻转」实验件：产出 libPlogFlip2.dylib
# 与只读版 libPlog.dylib 用同一份源码，靠 -DPLOG_FLIP_OS 打开实验分支，
# 日志写到 plogflip.log，两者互不干扰。
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_FLIP2=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogFlip2.dylib \
  -o libPlogFlip2.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogFlip2.dylib
  echo "[OK] 已 ldid 签名"
else
  echo "[提示] 未装 ldid，产物未签名（注入器一般会自动签名）"
fi
ls -lh libPlogFlip2.dylib

