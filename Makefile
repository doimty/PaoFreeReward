TARGET := iphone:clang:15.6:15.0
# 目标进程 BreezeGame 主二进制为 arm64（cpusubtype=0），
# arm64 切片即可被正确加载；arm64e 切片对该进程并非必需。
# control 里的 Architecture 写 iphoneos-arm64e 仅为满足设备 dpkg 的架构检查。
ARCHS = arm64
# 包内为 rootful 布局（/Library/...）。roothide 与 rootful 布局一致，
# 只有 rootless 才使用 /var/jb 前缀。显式写死，避免 Theos 默认值随版本变化。
PACKAGE_SCHEME = rootful
INSTALL_TARGET_PROCESSES = BreezeGame

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = PaoFreeReward
PaoFreeReward_FILES = Tweak.m
PaoFreeReward_CFLAGS = -fobjc-arc
PaoFreeReward_FRAMEWORKS = Foundation UIKit

include $(THEOS_MAKE_PATH)/tweak.mk
