THEOS ?= /var/mobile/theos

TARGET = iphone:clang:latest:15.0
ARCHS = arm64 arm64e

INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = DynamicIsland15

DynamicIsland15_FILES = Tweak.x
DynamicIsland15_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unused-function
DynamicIsland15_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore CoreMotion

SUBPROJECTS = prefs

include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/aggregate.mk
