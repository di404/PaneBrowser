APP_NAME := PaneBrowser
BUILD_DIR := build
APP_BUNDLE := $(BUILD_DIR)/$(APP_NAME).app
INSTALL_DIR := $(HOME)/.local/share/panebrowser
BIN_DIR := $(HOME)/.local/bin

.PHONY: all build icon install uninstall clean

all: build

icon: Assets/AppIcon.icns

Assets/AppIcon.icns: Assets/icon.png
	@mkdir -p $(BUILD_DIR)/AppIcon.iconset
	@sips -z 16 16     Assets/icon.png --out $(BUILD_DIR)/AppIcon.iconset/icon_16x16.png      >/dev/null
	@sips -z 32 32     Assets/icon.png --out $(BUILD_DIR)/AppIcon.iconset/icon_16x16@2x.png   >/dev/null
	@sips -z 32 32     Assets/icon.png --out $(BUILD_DIR)/AppIcon.iconset/icon_32x32.png      >/dev/null
	@sips -z 64 64     Assets/icon.png --out $(BUILD_DIR)/AppIcon.iconset/icon_32x32@2x.png   >/dev/null
	@sips -z 128 128   Assets/icon.png --out $(BUILD_DIR)/AppIcon.iconset/icon_128x128.png    >/dev/null
	@sips -z 256 256   Assets/icon.png --out $(BUILD_DIR)/AppIcon.iconset/icon_128x128@2x.png >/dev/null
	@sips -z 256 256   Assets/icon.png --out $(BUILD_DIR)/AppIcon.iconset/icon_256x256.png    >/dev/null
	@sips -z 512 512   Assets/icon.png --out $(BUILD_DIR)/AppIcon.iconset/icon_256x256@2x.png >/dev/null
	@sips -z 512 512   Assets/icon.png --out $(BUILD_DIR)/AppIcon.iconset/icon_512x512.png    >/dev/null
	@sips -z 1024 1024 Assets/icon.png --out $(BUILD_DIR)/AppIcon.iconset/icon_512x512@2x.png >/dev/null
	@iconutil -c icns $(BUILD_DIR)/AppIcon.iconset -o Assets/AppIcon.icns
	@rm -rf $(BUILD_DIR)/AppIcon.iconset

build: Sources/main.swift Info.plist
	@mkdir -p $(APP_BUNDLE)/Contents/MacOS $(APP_BUNDLE)/Contents/Resources
	@cp Info.plist $(APP_BUNDLE)/Contents/Info.plist
	@if [ -f Assets/AppIcon.icns ]; then cp Assets/AppIcon.icns $(APP_BUNDLE)/Contents/Resources/AppIcon.icns; fi
	swiftc -swift-version 5 -O -framework Cocoa -framework WebKit Sources/main.swift -o $(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)
	@echo "Built $(APP_BUNDLE) ($$(du -sh $(APP_BUNDLE) | cut -f1))"

install: build
	@mkdir -p $(INSTALL_DIR) $(BIN_DIR)
	@rm -rf $(INSTALL_DIR)/$(APP_NAME).app
	@cp -R $(APP_BUNDLE) $(INSTALL_DIR)/$(APP_NAME).app
	@printf '#!/bin/zsh\nAPP_PATH="$$HOME/.local/share/panebrowser/PaneBrowser.app"\nif [ "$$#" -eq 0 ]; then\n  open "$$APP_PATH"\nelse\n  open -a "$$APP_PATH" --args "$$@"\nfi\n' > $(BIN_DIR)/panebrowser
	@chmod +x $(BIN_DIR)/panebrowser
	@/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f $(INSTALL_DIR)/$(APP_NAME).app
	@echo "Installed to $(INSTALL_DIR)/$(APP_NAME).app and $(BIN_DIR)/panebrowser"

uninstall:
	@rm -rf $(INSTALL_DIR) $(BIN_DIR)/panebrowser
	@echo "Uninstalled PaneBrowser"

clean:
	@rm -rf $(BUILD_DIR)
