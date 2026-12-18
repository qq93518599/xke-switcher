#!/bin/bash
# Mac 本地编译 libXKE.dylib（如果你有 Mac / 黑苹果 / 云 Mac，直接跑这个）
set -e
cd "$(dirname "$0")"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)

clang -dynamiclib -fobjc-arc -fobjc-runtime=ios-13.0 -arch arm64 \
  -isysroot "$SDK" -miphoneos-version-min=13.0 \
  -framework Foundation -framework UIKit -framework AVFoundation -framework MediaPlayer \
  -install_name @rpath/libXKE.dylib \
  -o libXKE.dylib Tweak.m

# ad-hoc 签名（巨魔/TrollFools 注入需要）
if command -v ldid >/dev/null 2>&1; then
  ldid -S libXKE.dylib
  echo "[OK] 已 ldid 签名"
else
  echo "[提示] 未装 ldid，可先 brew install ldid 后重新执行"
fi

ls -lh libXKE.dylib
