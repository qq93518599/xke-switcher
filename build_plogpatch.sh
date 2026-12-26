#!/bin/bash
# 独立构建「Login 入口改 platformType=102(AndroidQQ)」实验件：产出 libPlogPatch.dylib
# 与只读版 libPlog.dylib 共用同一份源码，用 -DPLOG_PATCH_LOGIN 打开实验分支。
# 只改 1 条指令（带机器码校验），日志写到 plogpatch.log，互不干扰。
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_PATCH_LOGIN=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogPatch.dylib \
  -o libPlogPatch.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogPatch.dylib
  echo "[OK] 已 ldid 签名"
else
  echo "[提示] 未装 ldid，产物未签名（注入器一般会自动签名）"
fi
ls -lh libPlogPatch.dylib
