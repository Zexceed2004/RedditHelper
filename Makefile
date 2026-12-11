export THEOS_PACKAGE_SCHEME = rootless
TARGET := iphone:clang:latest:15.0
ARCHS = arm64
INSTALL_TARGET_PROCESSES = RedditApp

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = RedditHelper
RedditHelper_FILES = Tweak.x RHExtras.x RHLocation.x RHFilter.m RHPrefs.m RHSettingsUI.m
RedditHelper_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unused-function -Wno-unused-variable -Wno-error
RedditHelper_FRAMEWORKS = UIKit Foundation AVFoundation Photos CoreLocation MapKit

include $(THEOS_MAKE_PATH)/tweak.mk
