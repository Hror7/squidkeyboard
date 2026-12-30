TARGET := iphone:clang:latest:15.0
ARCHS = arm64e
# rootless build; convert with Patcher on device for roothide if needed.
THEOS_PACKAGE_SCHEME = rootless
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = KeyboardEnhance

KeyboardEnhance_FILES = Tweak.x
KeyboardEnhance_CFLAGS = -fobjc-arc -Wno-error=deprecated-declarations
KeyboardEnhance_FRAMEWORKS = UIKit Foundation

include $(THEOS_MAKE_PATH)/tweak.mk
