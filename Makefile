TARGET := iphone:clang:15.6:15.0
# 目标进程 BreezeGame 主二进制为 arm64（cpusubtype=0），
# arm64 切片即可被正确加载；arm64e 切片对该进程并非必需。
# control 里的 Architecture 写 iphoneos-arm64e 仅为满足设备 dpkg 的架构检查。
ARCHS = arm64
INSTALL_TARGET_PROCESSES = BreezeGame

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = PaoFreeReward
PaoFreeReward_FILES = Tweak.m
PaoFreeReward_CFLAGS = -fobjc-arc
PaoFreeReward_FRAMEWORKS = Foundation UIKit

include $(THEOS_MAKE_PATH)/tweak.mk
