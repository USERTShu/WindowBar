APP := build/WindowBar.app
EXEC := $(APP)/Contents/MacOS/WindowBar
SOURCES := $(wildcard Sources/*.swift)

.PHONY: build run
build: $(EXEC)

$(EXEC): $(SOURCES) Info.plist Makefile
	mkdir -p "$(APP)/Contents/MacOS" build/module-cache
	MACOSX_DEPLOYMENT_TARGET=13.0 xcrun swiftc -swift-version 5 -O -module-cache-path build/module-cache $(SOURCES) -o "$@"
	cp Info.plist "$(APP)/Contents/Info.plist"
	codesign --force --sign - "$(APP)"

run: build
	open "$(APP)"
