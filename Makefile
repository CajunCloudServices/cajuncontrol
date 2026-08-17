.PHONY: test build run

test:
	./tests/install_wda_test.sh
	./tests/smoke_test.sh

build:
	@if command -v xcodegen >/dev/null 2>&1; then \
		xcodegen generate; \
	else \
		echo "xcodegen not found — skipping xcodegen generate"; \
	fi

run: build
	xcodebuild -project CajunControl.xcodeproj -scheme CajunControl \
		-destination 'platform=macOS' -derivedDataPath build build
	open build/Build/Products/Debug/CajunControl.app
