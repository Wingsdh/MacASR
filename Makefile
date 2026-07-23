APP = MacASR
BUILD_DIR = build
APP_BUNDLE = $(BUILD_DIR)/$(APP).app
# 默认 ad-hoc 签名；有开发者证书可 make app CODESIGN_ID="Developer ID Application: ..."
CODESIGN_ID ?= -

.PHONY: build release test app run install clean

build:
	swift build

release:
	swift build -c release

test:
	swift test

app: release
	rm -rf $(APP_BUNDLE)
	mkdir -p $(APP_BUNDLE)/Contents/MacOS $(APP_BUNDLE)/Contents/Resources
	cp .build/release/$(APP) $(APP_BUNDLE)/Contents/MacOS/$(APP)
	cp Resources/Info.plist $(APP_BUNDLE)/Contents/Info.plist
	printf 'APPL????' > $(APP_BUNDLE)/Contents/PkgInfo
	codesign --force --sign "$(CODESIGN_ID)" $(APP_BUNDLE)
	@echo "✅ 已生成 $(APP_BUNDLE)"

run: app
	open $(APP_BUNDLE)

install: app
	rm -rf /Applications/$(APP).app
	cp -R $(APP_BUNDLE) /Applications/
	@echo "✅ 已安装到 /Applications/$(APP).app（重新安装后需要重新勾选辅助功能权限）"

clean:
	rm -rf .build $(BUILD_DIR)
