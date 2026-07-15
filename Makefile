SDKROOT := $(shell xcrun --show-sdk-path)
CC := $(shell xcrun -f clang)
ARCHS := -arch arm64 -arch arm64e
TARGET := build/libzestywin.dylib
BLACKLIST := zestyWin/libzestywin.dylib.blacklist
AMMONIA_TWEAKS_DIR := /var/ammonia/core/tweaks

.PHONY: all clean install

all: $(TARGET)

$(TARGET): zestyWin/zestyWin.m
	@mkdir -p build
	$(CC) -dynamiclib -fobjc-arc -fmodules -O2 $(ARCHS) -isysroot $(SDKROOT) \
		-mmacosx-version-min=11.0 \
		-framework Foundation -framework AppKit -framework Cocoa \
		-install_name @rpath/libzestywin.dylib -o $@ $<

install: $(TARGET)
	sudo install -m 755 $(TARGET) $(AMMONIA_TWEAKS_DIR)/libzestywin.dylib
	sudo install -m 644 $(BLACKLIST) $(AMMONIA_TWEAKS_DIR)/libzestywin.dylib.blacklist

clean:
	rm -f $(TARGET)
