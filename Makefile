.PHONY: test build install run

test:
	./tests/install_wda_test.sh
	./tests/smoke_test.sh
	./tests/wda_not_installed_test.sh
	./tests/wda_error_message_test.sh

build:
	@if command -v xcodegen >/dev/null 2>&1; then \
		xcodegen generate; \
	else \
		echo "xcodegen not found — skipping xcodegen generate"; \
	fi
	xcodebuild -scheme CajunControl -configuration Release \
		-destination 'platform=macOS' build

install: build
	@APP=$$(find ~/Library/Developer/Xcode/DerivedData -name "CajunControl.app" -path "*/Release/*" 2>/dev/null | head -1); \
	cp -R "$$APP" /Applications/CajunControl.app; \
	/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
		-f /Applications/CajunControl.app; \
	cp cajunctl ~/bin/cajunctl; \
	cp cajuncontrol-start ~/bin/cajuncontrol-start; \
	chmod +x ~/bin/cajuncontrol-start; \
	cp AGENTS.md ~/bin/AGENTS.md; \
	echo "Installed to /Applications/CajunControl.app + ~/bin/cajunctl"

run: build
	open /Applications/CajunControl.app
