APP = MacASR
BUILD_DIR = build
APP_BUNDLE = $(BUILD_DIR)/$(APP).app
# 默认 ad-hoc 签名；有开发者证书可 make app CODESIGN_ID="Developer ID Application: ..."
CODESIGN_ID ?= -

.PHONY: build release test uitest check app run install clean

build:
	swift build

release:
	swift build -c release

test:
	swift test

# GUI 自动化自检：真开窗、真投递按键，验证粘贴/快捷键录制这些单测覆盖不到的路径。
# 键盘事件只送 key window，而 key window 要求 App 处于激活态：
#   - 必须用 open（LaunchServices）启动，直接跑二进制拿不到激活权限；
#   - 必须去掉 LSUIElement，菜单栏应用 open 起来不会被激活。
# 所以自检跑的是同一份二进制、单独一个 .app 壳。
UITEST_APP = $(BUILD_DIR)/$(APP)SelfTest.app
UITEST_LOG = $(BUILD_DIR)/selftest.log
uitest: app
	@rm -rf $(UITEST_APP) $(UITEST_LOG)
	@cp -R $(APP_BUNDLE) $(UITEST_APP)
	@/usr/libexec/PlistBuddy -c "Delete :LSUIElement" $(UITEST_APP)/Contents/Info.plist
	@/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.macasr.app.selftest" $(UITEST_APP)/Contents/Info.plist
	@codesign --force --sign "$(CODESIGN_ID)" $(UITEST_APP) 2>/dev/null
	@open -W -n $(UITEST_APP) --args --selftest --log $(abspath $(UITEST_LOG))
	@cat $(UITEST_LOG)
	@grep -q '^EXIT 0$$' $(UITEST_LOG) || (echo "❌ 自检未通过"; exit 1)

check: test uitest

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
