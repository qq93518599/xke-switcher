#!/bin/bash
# 独立构建「安全只读版」：产出 libPlogSafe.dylib
# 完全不含 NSURLSession/NSURLConnection/fishhook/SSL 钩子，只按字段偏移读状态。
# 用途：当带钩子的版本闪退时，用这个先拿到快照（osType/pf/ServerList 等）。
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -DPLOG_NO_NET_HOOK=1 -DPLOG_SAFE_LOG=1 \
  -framework Foundation -framework UIKit -framework Security \
  -install_name @rpath/libPlogSafe.dylib \
  -o libPlogSafe.dylib PlogProbe.m fishhook.c

if command -v ldid >/dev/null 2>&1; then
  ldid -S libPlogSafe.dylib
  echo "[OK] 已 ldid 签名"
else
  echo "[提示] 未装 ldid，产物未签名（注入器一般会自动签名）"
fi
ls -lh libPlogSafe.dylib
