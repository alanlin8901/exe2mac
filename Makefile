override APP := build/Decant.app
override CONTENTS := $(APP)/Contents
SOURCES := $(wildcard Decant/*.swift Decant/Models/*.swift Decant/Services/*.swift \
                     Decant/ViewModels/*.swift Decant/Views/*.swift)
TARGET := $(shell /usr/bin/uname -m)-apple-macosx14.0

.PHONY: all
all: $(CONTENTS)/MacOS/Decant
	/bin/cp Decant/Info.plist "$(CONTENTS)/Info.plist"
ifneq ($(wildcard $(CONTENTS)/Resources),)
	/bin/rm -R "$(CONTENTS)/Resources"
endif
	/usr/bin/ditto Decant/Resources "$(CONTENTS)/Resources"
	/usr/bin/codesign --force --sign - "$(APP)"
	/usr/bin/codesign --verify --strict "$(APP)"

$(CONTENTS)/MacOS/Decant: $(SOURCES) Makefile
	/bin/mkdir -p "$(CONTENTS)/MacOS"
	/usr/bin/xcrun swiftc -parse-as-library -swift-version 6 -target $(TARGET) -O $(SOURCES) -o "$@"
