TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME ?= roothide

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = AutoDismissTouchID

AutoDismissTouchID_FILES = Tweak.x
AutoDismissTouchID_CFLAGS = -fobjc-arc -Wall -Wextra -Wno-unused-parameter
AutoDismissTouchID_FRAMEWORKS = UIKit Foundation

include $(THEOS_MAKE_PATH)/tweak.mk

after-install::
	install.exec "killall -9 SpringBoard"
