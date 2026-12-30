TARGET := iphone:clang:latest:15.0
ARCHS = arm64e
# rootless build; convert with Patcher on device for roothide if needed.
THEOS_PACKAGE_SCHEME = rootless
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = KeyboardEnhance

KeyboardEnhance_FILES = Tweak.x
KeyboardEnhance_CFLAGS = -fobjc-arc -Wno-error=deprecated-declarations -Wno-unused-parameter -Wno-unused-variable
KeyboardEnhance_FRAMEWORKS = UIKit Foundation AudioToolbox JavaScriptCore

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += prefs
include $(THEOS_MAKE_PATH)/aggregate.mk
