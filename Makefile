TARGET := iphone:clang:latest:15.0
ARCHS = arm64
INSTALL_TARGET_PROCESSES = BreezeGame

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = PaoFreeReward
PaoFreeReward_FILES = Tweak.m
PaoFreeReward_CFLAGS = -fobjc-arc
PaoFreeReward_FRAMEWORKS = Foundation UIKit

include $(THEOS_MAKE_PATH)/tweak.mk
