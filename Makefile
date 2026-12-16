PACKAGES := PlatformKit AnnotationKit AnnotationRender CaptureKit CameraKit LibraryKit AppShell
CONFIG ?= Debug
APP := build/Build/Products/$(CONFIG)/Chalkcast.app

.PHONY: project build test lint format run clean

project:
	xcodegen generate --quiet

build: project
	xcodebuild -project Chalkcast.xcodeproj -scheme Chalkcast -configuration $(CONFIG) \
		-derivedDataPath build -destination 'platform=macOS' -quiet build
	@echo "Built $(APP)"

# make test            -> every package
# make test PACKAGES=CaptureKit
test:
	@set -e; for p in $(PACKAGES); do echo "== $$p"; swift test --package-path Packages/$$p -Xswiftc -warnings-as-errors; done

lint:
	xcrun swift-format lint --strict --recursive --configuration .swift-format App Packages/*/Sources Packages/*/Tests Packages/*/Package.swift

format:
	xcrun swift-format format --in-place --recursive --configuration .swift-format App Packages/*/Sources Packages/*/Tests Packages/*/Package.swift

run: build
	open $(APP)

clean:
	rm -rf build Chalkcast.xcodeproj Packages/*/.build
