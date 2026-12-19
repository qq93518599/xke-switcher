#!/bin/bash
# 精简版：只有装扮 / 隐藏，产出 libXKELite.dylib（编译 TweakLite.m，不动 Tweak.m）
set -e
cd "$(dirname "$0")"
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -framework Foundation -framework UIKit -framework AVFoundation -framework MediaPlayer \
  -install_name @rpath/libXKELite.dylib \
  -o libXKELite.dylib ../TweakLite.m
if command -v ldid >/dev/null 2>&1; then
  ldid -S libXKELite.dylib
  echo "[OK] 已 ldid 签名"
else
  echo "[提示] 未装 ldid，可先 brew install ldid 后重新执行"
fi
ls -lh libXKELite.dylib
