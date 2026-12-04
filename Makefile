TARGET := iphone:clang:15.6:15.0
ARCHS = arm64 arm64e
INSTALL_TARGET_PROCESSES = BreezeGame

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = PaoFreeReward
PaoFreeReward_FILES = Tweak.m
PaoFreeReward_CFLAGS = -fobjc-arc
PaoFreeReward_FRAMEWORKS = Foundation UIKit

include $(THEOS_MAKE_PATH)/tweak.mk
