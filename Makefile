APP_NAME   = DisplayDeck
BUNDLE     = $(APP_NAME).app

CC         = clang
CFLAGS     = -fobjc-arc -Wall -Wextra -O2 -fstack-protector-strong \
             -mmacosx-version-min=14.0 -MMD -MP
INCLUDES   = -Isrc/app -Isrc/common -Isrc/display -Isrc/power \
             -Isrc/transparency -Isrc/window -Isrc/remote -Isa
FRAMEWORKS = -framework Cocoa -framework CoreGraphics -framework IOKit \
             -framework ServiceManagement -framework UserNotifications \
             -framework CoreDisplay -framework Metal -framework QuartzCore \
             -framework ApplicationServices -framework Carbon \
             -framework ScreenCaptureKit -framework CoreMedia -framework CoreVideo \
             -framework IOSurface -framework ColorSync
SOURCES    = $(wildcard src/*.m src/*/*.m)
OBJECTS    = $(SOURCES:.m=.o)
DEPS       = $(SOURCES:.m=.d)
EXECUTABLE = $(APP_NAME)

SIGN_KEYCHAIN    = $(HOME)/Library/Keychains/displaydeck-signing.keychain-db
SIGN_KEYCHAIN_PW = displaydeck
SIGN_ID := $(shell security find-identity -p codesigning "$(SIGN_KEYCHAIN)" 2>/dev/null | grep -o "DisplayDeck Self-Signed" | head -1)
ifeq ($(strip $(SIGN_ID)),)
CODESIGN_ID  = -
CODESIGN_KC  =
SIGN_LABEL   = ad-hoc
else
CODESIGN_ID  = DisplayDeck Self-Signed
CODESIGN_KC  = --keychain "$(SIGN_KEYCHAIN)"
SIGN_LABEL   = DisplayDeck Self-Signed (stable)
endif

SA_DIR     = sa
SA_FLAGS   = -O2 -arch arm64e -mmacosx-version-min=11.0
SA_BIN     = $(SA_DIR)/bin

.PHONY: all clean bundle sign install uninstall icon sa zip signing-identity test analyze

all: bundle sign

-include $(DEPS)

%.o: %.m
	$(CC) $(CFLAGS) $(INCLUDES) -c $< -o $@

$(EXECUTABLE): $(OBJECTS)
	$(CC) $(CFLAGS) $(FRAMEWORKS) $(OBJECTS) -o $@

tests/run: tests/main.m $(filter-out src/main.o src/app/AppDelegate.o,$(OBJECTS))
	$(CC) $(CFLAGS) $(INCLUDES) $(FRAMEWORKS) $^ -o $@

test: tests/run
	@tests/run

ANALYZE    = --analyze -Wall -Wextra -Werror -Xclang -analyzer-werror -Xclang -analyzer-output=text
ANALYZED   = $(patsubst %,analyze/%,$(SOURCES) tests/main.m $(wildcard tools/*.m sa/*.m))

.PHONY: $(ANALYZED)
analyze: $(ANALYZED)

$(filter analyze/sa/%,$(ANALYZED)): analyze/%:
	@$(CC) $(SA_FLAGS) $(ANALYZE) $*

$(filter-out analyze/sa/%,$(ANALYZED)): analyze/%:
	@$(CC) $(CFLAGS) $(INCLUDES) $(ANALYZE) -MF /dev/null $*

$(SA_BIN)/loader: $(SA_DIR)/loader.m
	@mkdir -p $(SA_BIN)
	@$(CC) $(SA_FLAGS) -framework Cocoa $(SA_DIR)/loader.m -o $@
	@codesign -f -s - $@

$(SA_BIN)/payload: $(SA_DIR)/payload.m $(SA_DIR)/protocol.h
	@mkdir -p $(SA_BIN)
	@$(CC) $(SA_FLAGS) -shared -fPIC -F /System/Library/PrivateFrameworks \
	    -framework SkyLight -framework Foundation $(SA_DIR)/payload.m -o $@
	@codesign -f -s - $@

sa: $(SA_BIN)/loader $(SA_BIN)/payload
	@echo "Built scripting addition (arm64e)"

AppIcon.icns: tools/build_icon.m
	@tmp=$$(mktemp -d) && trap 'rm -rf "$$tmp"' EXIT && \
	$(CC) -fobjc-arc -mmacosx-version-min=14.0 -framework Cocoa tools/build_icon.m -o "$$tmp/build_icon" && \
	"$$tmp/build_icon" "$$tmp/AppIcon.iconset" && \
	iconutil -c icns "$$tmp/AppIcon.iconset" -o $@
	@echo "Built AppIcon.icns"

icon: AppIcon.icns

bundle: $(EXECUTABLE) AppIcon.icns sa
	@mkdir -p "$(BUNDLE)/Contents/MacOS"
	@mkdir -p "$(BUNDLE)/Contents/Resources/sa"
	@cp $(EXECUTABLE) "$(BUNDLE)/Contents/MacOS/$(EXECUTABLE)"
	@cp resources/Info.plist "$(BUNDLE)/Contents/Info.plist"
	@cp AppIcon.icns "$(BUNDLE)/Contents/Resources/AppIcon.icns"
	@cp $(SA_BIN)/loader $(SA_BIN)/payload "$(BUNDLE)/Contents/Resources/sa/"
	@/bin/echo -n "APPL????" > "$(BUNDLE)/Contents/PkgInfo"
	@echo "Built $(BUNDLE)"

sign: bundle
	@if [ "$(CODESIGN_ID)" != "-" ]; then \
	    security unlock-keychain -p "$(SIGN_KEYCHAIN_PW)" "$(SIGN_KEYCHAIN)" 2>/dev/null || true; fi
	@codesign --force --sign "$(CODESIGN_ID)" $(CODESIGN_KC) "$(BUNDLE)/Contents/MacOS/$(EXECUTABLE)"
	@codesign --force --sign "$(CODESIGN_ID)" $(CODESIGN_KC) "$(BUNDLE)"
	@echo "Signed $(BUNDLE) ($(SIGN_LABEL))"

signing-identity:
	@if [ -e "$(SIGN_KEYCHAIN)" ]; then \
	    echo "$(SIGN_KEYCHAIN) already exists. A different identity would make macOS ask for every permission again."; exit 1; fi
	@set -e; tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; \
	OSSL=$$(command -v /opt/homebrew/bin/openssl || command -v openssl); \
	KC="$(SIGN_KEYCHAIN)"; PW="$(SIGN_KEYCHAIN_PW)"; \
	printf '[req]\ndistinguished_name=dn\nx509_extensions=v3\nprompt=no\n[dn]\nCN=DisplayDeck Self-Signed\n[v3]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' > "$$tmp/dd.cnf"; \
	$$OSSL req -x509 -newkey rsa:2048 -keyout "$$tmp/dd.key" -out "$$tmp/dd.crt" -days 7300 -nodes -config "$$tmp/dd.cnf" -extensions v3; \
	$$OSSL pkcs12 -export -legacy -inkey "$$tmp/dd.key" -in "$$tmp/dd.crt" -out "$$tmp/dd.p12" -name "DisplayDeck Self-Signed" -passout pass:"$$PW"; \
	security create-keychain -p "$$PW" "$$KC"; \
	security set-keychain-settings "$$KC"; \
	security unlock-keychain -p "$$PW" "$$KC"; \
	security import "$$tmp/dd.p12" -k "$$KC" -P "$$PW" -T /usr/bin/codesign -A; \
	security set-key-partition-list -S apple-tool:,apple:,unsigned: -s -k "$$PW" "$$KC" >/dev/null; \
	security list-keychains -d user | sed 's/^ *"//; s/"$$//' | tr '\n' '\0' | xargs -0 security list-keychains -d user -s "$$KC"; \
	echo "Created signing identity:"; security find-identity -p codesigning "$$KC"

QUIT_APP = pkill -x $(APP_NAME) && for i in $$(seq 50); do pgrep -qx $(APP_NAME) || break; sleep 0.1; done; true

install: all
	@$(QUIT_APP)
	@rm -rf "/Applications/$(BUNDLE)"
	@cp -R "$(BUNDLE)" /Applications/
	@open "/Applications/$(BUNDLE)"
	@echo "Installed and opened /Applications/$(BUNDLE)"

zip: all
	@rm -f "$(APP_NAME).app.zip"
	@ditto -c -k --keepParent "$(BUNDLE)" "$(APP_NAME).app.zip"
	@echo "Wrote $(APP_NAME).app.zip ($$(shasum -a 256 "$(APP_NAME).app.zip" | cut -d' ' -f1))"

uninstall:
	@$(QUIT_APP)
	@rm -rf "/Applications/$(BUNDLE)"
	@echo "Removed /Applications/$(BUNDLE)"
	@if [ -e /Library/DisplayDeck ] || ls /etc/sudoers.d/displaydeck* >/dev/null 2>&1; then \
	    echo "Removing scripting addition (requires admin)…"; \
	    sudo rm -rf /Library/DisplayDeck /etc/sudoers.d/displaydeck* && \
	    echo "Removed scripting addition + sudoers entry"; \
	fi

clean:
	@rm -f $(OBJECTS) $(DEPS) $(EXECUTABLE) tests/run tests/run.d AppIcon.icns "$(APP_NAME).app.zip"
	@rm -rf "$(BUNDLE)" $(SA_BIN)
	@echo "Cleaned"
