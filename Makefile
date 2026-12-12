# NivoVK Makefile — builds nivovk (CLI + Cocoa Launcher) and nivovk-panel
# Copyright 2026 Sercan Firat (Nivogli), Apache-2.0

PREFIX ?= /opt/homebrew
CC      = clang
CFLAGS  = -fobjc-arc -O2 -Wall -Werror -mmacosx-version-min=15.0
LDFLAGS = -framework Cocoa -framework UniformTypeIdentifiers

BUILD_DIR = build

.PHONY: all clean install

all: $(BUILD_DIR)/nivovk $(BUILD_DIR)/nivovk-panel

$(BUILD_DIR):
	mkdir -p $(BUILD_DIR)

$(BUILD_DIR)/nivovk: src/nivovk_launcher.m | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $<
	codesign --force --sign - $@

$(BUILD_DIR)/nivovk-panel: src/nivovk_panel.m | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $<
	codesign --force --sign - $@

install: all
	install -d $(DESTDIR)$(PREFIX)/bin $(DESTDIR)$(PREFIX)/share/nivovk/assets $(DESTDIR)$(PREFIX)/share/nivovk/luts $(DESTDIR)$(PREFIX)/share/nivovk/dlss/nvlayer $(DESTDIR)$(PREFIX)/share/nivovk/dlss/ngxcore $(DESTDIR)$(PREFIX)/share/nivovk/dlss/nvapi
	install -m 755 $(BUILD_DIR)/nivovk $(DESTDIR)$(PREFIX)/bin/nivovk
	install -m 755 $(BUILD_DIR)/nivovk-panel $(DESTDIR)$(PREFIX)/bin/nivovk-panel
	install -m 644 assets/nivovk-icon.png $(DESTDIR)$(PREFIX)/share/nivovk/assets/nivovk-icon.png
	install -m 644 assets/NivoVK.icns $(DESTDIR)$(PREFIX)/share/nivovk/assets/NivoVK.icns
	install -m 644 luts/*.cube $(DESTDIR)$(PREFIX)/share/nivovk/luts/
	install -m 644 dlss/nvlayer/VkLayer_enshrouded_nvidia_id.json $(DESTDIR)$(PREFIX)/share/nivovk/dlss/nvlayer/
	install -m 755 dlss/nvlayer/libVkLayer_enshrouded_nvidia_id.dylib $(DESTDIR)$(PREFIX)/share/nivovk/dlss/nvlayer/
	install -m 644 dlss/ngxcore/_nvngx.dll $(DESTDIR)$(PREFIX)/share/nivovk/dlss/ngxcore/
	install -m 644 dlss/ngxcore/ngxtrust.exe $(DESTDIR)$(PREFIX)/share/nivovk/dlss/ngxcore/
	install -m 644 dlss/nvapi/nvapi64.dll $(DESTDIR)$(PREFIX)/share/nivovk/dlss/nvapi/

clean:
	rm -rf $(BUILD_DIR)
