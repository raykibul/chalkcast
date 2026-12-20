PACKAGES := PlatformKit AnnotationKit AnnotationRender CaptureKit CameraKit LibraryKit StudioKit AppShell
CONFIG ?= Debug
APP := build/Build/Products/$(CONFIG)/Chalkcast.app

.PHONY: project build test lint format run clean icon release dmg verify-dmg notarize test-scripts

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

test-scripts:
	scripts/test-check-updates.sh

lint:
	xcrun swift-format lint --strict --recursive --configuration .swift-format App scripts Packages/*/Sources Packages/*/Tests Packages/*/Package.swift

format:
	xcrun swift-format format --in-place --recursive --configuration .swift-format App scripts Packages/*/Sources Packages/*/Tests Packages/*/Package.swift

run: build
	open $(APP)

# Draws App/Assets.xcassets/AppIcon.appiconset again.
icon:
	swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset

# Universal Release build, signed for development.
release:
	scripts/build-release.sh

# DMG of that build, for this Mac only.
dmg: release
	scripts/make-dmg.sh

# Mounts the DMG, checks it and starts a copy of the app in a sandbox.
verify-dmg: dmg
	scripts/verify-dmg.sh "$$(ls -t build/Chalkcast-*.dmg | head -1)"

# The DMG that people download. Needs a Developer ID certificate, and a feed for updates unless UPDATES=off; see
# docs/releasing.md.
notarize:
	scripts/notarize.sh

clean:
	rm -rf build Chalkcast.xcodeproj Packages/*/.build
