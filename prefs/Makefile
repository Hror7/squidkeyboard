TARGET := iphone:clang:latest:15.0
ARCHS = arm64e
THEOS_PACKAGE_SCHEME = rootless

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = KeyboardEnhancePrefs

KeyboardEnhancePrefs_FILES = KEPrefs.m
KeyboardEnhancePrefs_INSTALL_PATH = /Library/PreferenceBundles
KeyboardEnhancePrefs_FRAMEWORKS = UIKit Foundation
KeyboardEnhancePrefs_PRIVATE_FRAMEWORKS = Preferences
KeyboardEnhancePrefs_CFLAGS = -fobjc-arc -Wno-error=deprecated-declarations -Wno-unused-parameter -Wno-unused-variable

include $(THEOS_MAKE_PATH)/bundle.mk
