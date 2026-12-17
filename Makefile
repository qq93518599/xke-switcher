# Theos Makefile — 如果你用 Theos 编译（把 Tweak.m 放进 Theos 工程 src/）
# 这里给的是独立 make 参考，实际最简单是用 build.sh 或 GitHub Actions。

ARCHS = arm64
TARGET = iphone:clang:13.0:13.0

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = XKE
XKE_FILES = Tweak.m
XKE_FRAMEWORKS = Foundation UIKit

include $(THEOS_MAKE_PATH)/tweak.mk
