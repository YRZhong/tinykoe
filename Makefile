.PHONY: build generate run install clean

APP_NAME     := tinykoe
BUILD_DIR    := build
APP_PATH     := $(BUILD_DIR)/Build/Products/Release/$(APP_NAME).app
MOE_IDENTITY := Developer ID Application: MOE AI LLC (NCFNX3LJ83)
DEV_IDENTITY := TinyKoe Dev
ENTITLEMENTS := TinyKoe/TinyKoe.entitlements

build: generate
	xcodebuild -project TinyKoe.xcodeproj -scheme TinyKoe -configuration Release \
		-derivedDataPath $(BUILD_DIR) ARCHS=arm64 ONLY_ACTIVE_ARCH=NO build | tail -n 5
	@if security find-identity -p codesigning -v 2>/dev/null | grep -q "$(MOE_IDENTITY)"; then \
		SIGN_ID="$(MOE_IDENTITY)"; \
		RUNTIME_FLAG="--options runtime"; \
		echo "Signing with '$$SIGN_ID' (permissions survive rebuilds)"; \
	elif security find-identity -p codesigning -v 2>/dev/null | grep -q "$(DEV_IDENTITY)"; then \
		SIGN_ID="$(DEV_IDENTITY)"; \
		RUNTIME_FLAG=""; \
		echo "Signing with '$$SIGN_ID' (permissions survive rebuilds)"; \
	else \
		SIGN_ID="-"; \
		RUNTIME_FLAG=""; \
		echo "No signing identity found in login keychain: ad-hoc signing."; \
	fi; \
	SPARKLE="$(APP_PATH)/Contents/Frameworks/Sparkle.framework/Versions/B"; \
	if [ -d "$$SPARKLE" ]; then \
		codesign --force --sign "$$SIGN_ID" $$RUNTIME_FLAG --timestamp=none \
			"$$SPARKLE/XPCServices/Installer.xpc" \
			"$$SPARKLE/XPCServices/Downloader.xpc" \
			"$$SPARKLE/Autoupdate" \
			"$$SPARKLE/Updater.app" \
			"$(APP_PATH)/Contents/Frameworks/Sparkle.framework"; \
	fi; \
	codesign --force --sign "$$SIGN_ID" $$RUNTIME_FLAG --entitlements $(ENTITLEMENTS) --timestamp=none "$(APP_PATH)"
	@du -sh "$(APP_PATH)"

generate:
	xcodegen generate --quiet

run: build
	-pkill -x $(APP_NAME); sleep 0.3
	open "$(APP_PATH)"

install: build
	-pkill -x $(APP_NAME); sleep 0.3
	rm -rf "/Applications/$(APP_NAME).app"
	ditto "$(APP_PATH)" "/Applications/$(APP_NAME).app"
	open "/Applications/$(APP_NAME).app"

clean:
	rm -rf $(BUILD_DIR) TinyKoe.xcodeproj
