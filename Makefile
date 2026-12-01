APP := build/LogoLight.app
INSTALL_DIR ?= /Applications

# Local candidate never terminates existing apps by process name.

.PHONY: build test app dist run install uninstall clean

## build: compile everything (debug)
build:
	swift build

## test: run the test suite
test:
	swift run LogoLightTests

## app: build build/LogoLight.app
app:
	scripts/build-local-app.sh

## dist: publishing is gated for this local candidate
dist:
	@echo "Distribution is not enabled for the local candidate."
	@exit 1

## run: build and open the automatic-lighting app without killing other processes
run: app
	open $(APP)

## install/uninstall: require a separately validated installation plan
install uninstall:
	@echo "Use build/LogoLight.app directly. Installation/removal is gated; no files changed."
	@exit 1

clean:
	rm -rf .build build
