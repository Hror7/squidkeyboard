TARGET := iphone:clang:latest:15.0
ARCHS = arm64e
# roothide: Theos newer supports THEOS_PACKAGE_SCHEME=roothide
# If your Theos doesn't support it, use rootless and convert with Patcher on device.
THEOS_PACKAGE_SCHEME = roothide
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = SquidKeyboard

SquidKeyboard_FILES = Tweak.x
SquidKeyboard_CFLAGS = -fobjc-arc
SquidKeyboard_FRAMEWORKS = UIKit Foundation

include $(THEOS_MAKE_PATH)/tweak.mk
