TARGET := iphone:clang:latest:15.0
ARCHS = arm64e
THEOS_PACKAGE_SCHEME = rootless

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = KeyboardEnhancePrefs

KeyboardEnhancePrefs_FILES = KEPrefs.m
KeyboardEnhancePrefs_INSTALL_PATH = /Library/PreferenceBundles
KeyboardEnhancePrefs_FRAMEWORKS = UIKit Foundation
# Preferences is a private framework and the Xcode SDK on CI ships no
# linkable stub for it (ld: framework 'Preferences' not found), so do not
# link it. KEPrefs.m declares PSListController/PSSpecifier itself and the
# symbols resolve at load time inside the Settings process, where
# PreferenceLoader loads this bundle and Preferences is already loaded.
KeyboardEnhancePrefs_LDFLAGS = -undefined dynamic_lookup
KeyboardEnhancePrefs_CFLAGS = -fobjc-arc -Wno-error=deprecated-declarations -Wno-unused-parameter -Wno-unused-variable

include $(THEOS_MAKE_PATH)/bundle.mk
