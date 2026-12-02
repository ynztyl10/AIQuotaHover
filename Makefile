APP_NAME := AIQuotaHover
BUNDLE_ID := com.local.ai-quota-hover
VERSION ?= 1.1.0
DIST_DIR := dist

.PHONY: all build install package clean setup-signing test

all: build

setup-signing:
	bash ./setup-local-signing.sh

build:
	swift build -c release

test:
	bash Scripts/test-coverage.sh

install:
	chmod +x ./install.sh
	./install.sh

package: build
	bash ./package-app.sh ".build/release/$(APP_NAME)" "$(VERSION)" "$(DIST_DIR)"

clean:
	swift package clean
	rm -rf "$(DIST_DIR)"
