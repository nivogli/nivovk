# NivoVK Makefile — builds nivovk (CLI + Cocoa Launcher) and nivovk-panel
# Copyright 2026 Sercan Firat (Nivogli), Apache-2.0

PREFIX ?= /opt/homebrew
CC      = clang
CFLAGS  = -fobjc-arc -O2 -Wall -Werror -mmacosx-version-min=15.0
LDFLAGS = -framework Cocoa -framework IOKit -framework QuartzCore -framework UniformTypeIdentifiers
PHONE_LIBS = -framework Network -framework Security -framework CoreImage

BUILD_DIR = build

.PHONY: all clean install xess fgwarp-test mfx-hook-test status-route-test ui-test known-test home-test drivers-test phone-test report-test bottles-test stutter-test controller-test ux-diag-test v057-test

all: $(BUILD_DIR)/nivovk $(BUILD_DIR)/nivovk-panel $(BUILD_DIR)/nivovk-translate $(BUILD_DIR)/libnivovk_d3dm_mako.dylib $(BUILD_DIR)/libnivovk_winemac.dylib $(BUILD_DIR)/libnivovk_winemetal.dylib $(BUILD_DIR)/libnivovk_loopback.dylib $(BUILD_DIR)/libnivovk_fsr4.dylib

$(BUILD_DIR):
	mkdir -p $(BUILD_DIR)

$(BUILD_DIR)/nivovk: src/nivovk_launcher.m src/launcher_ui.h src/logs_ui.h src/watch.h src/game_compat.h src/pe_check.h src/libraries.h src/steam_options.h src/shared_images.h src/storage.h src/stutter.h src/thermal.h src/controller.h src/report.h src/compat.h src/store_apps.h src/mako_pin.h src/nivo_ui_kit.h | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $<
	codesign --force --sign - $@

$(BUILD_DIR)/nivovk-panel: src/nivovk_panel.m src/mako_pin.h src/thermal.h src/nivo_ui_kit.h src/phone.h | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(LDFLAGS) $(PHONE_LIBS) -o $@ $<
	codesign --force --sign - $@

# Live translation (Apple's Translation framework has no Objective-C interface)
$(BUILD_DIR)/nivovk-translate: src/translate/translate.swift | $(BUILD_DIR)
	swiftc -O -parse-as-library -target arm64-apple-macos26.0 -o $@ $<
	codesign --force --sign - $@

$(BUILD_DIR)/libnivovk_d3dm_mako.dylib: src/mako/d3dm_mako_hook.m src/mako/d3dm_fg_probe.m src/mako/d3dm_fg_cap.m src/mako/d3dm_fg_probe.h src/mako/mfx_depth.h src/mako/mtl_mako_fg.m src/mako/mtl_mako_fg.h src/mako/mtl_types.h src/mako/d3dm_fgwarp.m src/mako/d3dm_fgwarp.h src/fgwarp/mtl_fgwarp.m src/fgwarp/mtl_fgwarp.h src/fgwarp/mtl_fgwarp_msl.h | $(BUILD_DIR)
	$(CC) -fno-objc-arc -O2 -Wall -Werror -mmacosx-version-min=26.0 -dynamiclib -Isrc/mako \
		-install_name @rpath/libnivovk_d3dm_mako.dylib \
		-framework Cocoa -framework Metal -framework MetalFX -framework IOSurface -framework QuartzCore \
		-o $@ src/mako/d3dm_mako_hook.m src/mako/d3dm_fg_probe.m src/mako/d3dm_fg_cap.m src/mako/mtl_mako_fg.m src/mako/d3dm_fgwarp.m src/fgwarp/mtl_fgwarp.m
	codesign --force --sign - $@

# Stands in for Wine's winemac.so, which it loads as winemac-mach9.so beside it (see src/winemac/game_name.m).
# It is in every game, so it also holds the guard against FSR 4's crash on quitting (src/winemac/fsr4_exit_guard.cpp).
$(BUILD_DIR)/libnivovk_winemac.dylib: src/winemac/game_name.m src/winemac/fsr4_exit_guard.cpp src/store_apps.h src/winemac/winemac.tbd | $(BUILD_DIR)
	$(CC) -std=c++17 -O2 -Wall -Werror -arch arm64 -mmacosx-version-min=26.0 -c -o $(BUILD_DIR)/fsr4_exit_guard.o src/winemac/fsr4_exit_guard.cpp
	$(CC) -fobjc-arc -O2 -Wall -Werror -arch arm64 -mmacosx-version-min=26.0 -dynamiclib \
		-install_name @rpath/winemac.so -Wl,-rpath,@loader_path \
		-Wl,-reexport_library,src/winemac/winemac.tbd -framework Cocoa -lc++ -o $@ src/winemac/game_name.m $(BUILD_DIR)/fsr4_exit_guard.o
	codesign --force --sign - $@

# Stands in for the winemetal.so link in DXMT's folder (see src/dxmt/winemetal_hook.c)
$(BUILD_DIR)/libnivovk_winemetal.dylib: src/dxmt/winemetal_hook.c src/store_apps.h src/dxmt/winemetal.tbd | $(BUILD_DIR)
	$(CC) -O2 -Wall -Werror -arch arm64 -mmacosx-version-min=26.0 -dynamiclib \
		-install_name @rpath/nivovk-winemetal.so \
		-Wl,-reexport_library,src/dxmt/winemetal.tbd -o $@ src/dxmt/winemetal_hook.c
	codesign --force --sign - $@

# Loaded into NivoVK's copy of wineserver (see src/wineserver/loopback.c)
$(BUILD_DIR)/libnivovk_loopback.dylib: src/wineserver/loopback.c | $(BUILD_DIR)
	$(CC) -O2 -Wall -Werror -arch arm64 -mmacosx-version-min=26.0 -dynamiclib \
		-install_name @rpath/libnivovk_loopback.dylib -o $@ $<
	codesign --force --sign - $@

# Runs the downloaded FSR 4 models for KosmicKrisp and D3DMetal (see src/fsr4/fsr4_connector.m)
$(BUILD_DIR)/libnivovk_fsr4.dylib: src/fsr4/fsr4_connector.m | $(BUILD_DIR)
	$(CC) -fobjc-arc -O2 -Wall -Werror -fvisibility=hidden -arch arm64 -mmacosx-version-min=26.0 -dynamiclib \
		-install_name @rpath/libnivovk_fsr4.dylib -framework Foundation -framework Metal -o $@ $<
	codesign --force --sign - $@

# Rebuild the Intel XeSS builtin stand-in (requires x86_64-w64-mingw32-clang).
MINGW_CC ?= x86_64-w64-mingw32-clang
xess: dlss/xess/libxess.c dlss/xess/mark_wine_builtin.py
	$(MINGW_CC) -O2 -Wall -Werror -shared -o dlss/xess/libxess.dll dlss/xess/libxess.c
	python3 dlss/xess/mark_wine_builtin.py dlss/xess/libxess.dll
	mkdir -p dlss/xess/aarch64-windows dlss/xess/x86_64-windows
	cp dlss/xess/libxess.dll dlss/xess/aarch64-windows/libxess.dll
	cp dlss/xess/libxess.dll dlss/xess/x86_64-windows/libxess.dll

install: all
	install -d $(DESTDIR)$(PREFIX)/bin $(DESTDIR)$(PREFIX)/share/nivovk/assets $(DESTDIR)$(PREFIX)/share/nivovk/luts $(DESTDIR)$(PREFIX)/share/nivovk/lib $(DESTDIR)$(PREFIX)/share/nivovk/gptk $(DESTDIR)$(PREFIX)/share/nivovk/dlss/nvlayer $(DESTDIR)$(PREFIX)/share/nivovk/dlss/ngxcore $(DESTDIR)$(PREFIX)/share/nivovk/dlss/nvapi $(DESTDIR)$(PREFIX)/share/nivovk/dlss/xess
	install -m 755 $(BUILD_DIR)/nivovk $(DESTDIR)$(PREFIX)/bin/nivovk
	install -m 755 $(BUILD_DIR)/nivovk-panel $(DESTDIR)$(PREFIX)/bin/nivovk-panel
	install -m 755 $(BUILD_DIR)/nivovk-translate $(DESTDIR)$(PREFIX)/bin/nivovk-translate
	install -m 755 $(BUILD_DIR)/libnivovk_d3dm_mako.dylib $(DESTDIR)$(PREFIX)/share/nivovk/lib/libnivovk_d3dm_mako.dylib
	install -m 755 $(BUILD_DIR)/libnivovk_winemac.dylib $(DESTDIR)$(PREFIX)/share/nivovk/lib/libnivovk_winemac.dylib
	install -m 755 $(BUILD_DIR)/libnivovk_winemetal.dylib $(DESTDIR)$(PREFIX)/share/nivovk/lib/libnivovk_winemetal.dylib
	install -m 755 $(BUILD_DIR)/libnivovk_loopback.dylib $(DESTDIR)$(PREFIX)/share/nivovk/lib/libnivovk_loopback.dylib
	install -m 755 $(BUILD_DIR)/libnivovk_fsr4.dylib $(DESTDIR)$(PREFIX)/share/nivovk/lib/libnivovk_fsr4.dylib
	install -m 644 gptk/License.rtf $(DESTDIR)$(PREFIX)/share/nivovk/gptk/License.rtf
	install -m 644 assets/nivovk-icon.png $(DESTDIR)$(PREFIX)/share/nivovk/assets/nivovk-icon.png
	install -m 644 assets/NivoVK.icns $(DESTDIR)$(PREFIX)/share/nivovk/assets/NivoVK.icns
	install -m 644 luts/*.cube $(DESTDIR)$(PREFIX)/share/nivovk/luts/
	install -m 644 dlss/nvlayer/VkLayer_enshrouded_nvidia_id.json $(DESTDIR)$(PREFIX)/share/nivovk/dlss/nvlayer/
	install -m 755 dlss/nvlayer/libVkLayer_enshrouded_nvidia_id.dylib $(DESTDIR)$(PREFIX)/share/nivovk/dlss/nvlayer/
	install -m 644 dlss/ngxcore/_nvngx.dll $(DESTDIR)$(PREFIX)/share/nivovk/dlss/ngxcore/
	install -m 644 dlss/ngxcore/ngxtrust.exe $(DESTDIR)$(PREFIX)/share/nivovk/dlss/ngxcore/
	install -m 644 dlss/nvapi/nvapi64.dll $(DESTDIR)$(PREFIX)/share/nivovk/dlss/nvapi/
	install -m 644 dlss/xess/libxess.dll $(DESTDIR)$(PREFIX)/share/nivovk/dlss/xess/
	mkdir -p $(DESTDIR)$(PREFIX)/share/nivovk/dlss/xess/aarch64-windows $(DESTDIR)$(PREFIX)/share/nivovk/dlss/xess/x86_64-windows
	install -m 644 dlss/xess/libxess.dll $(DESTDIR)$(PREFIX)/share/nivovk/dlss/xess/aarch64-windows/
	install -m 644 dlss/xess/libxess.dll $(DESTDIR)$(PREFIX)/share/nivovk/dlss/xess/x86_64-windows/

# The tested games and the Ray tracing option, in an empty settings folder of its own: make known-test [OUT=<folder for pictures>]
known-test: | $(BUILD_DIR)
	python3 -m unittest discover compat/tests
	$(CC) -fobjc-arc -O1 -Wno-unused-function -mmacosx-version-min=15.0 $(LDFLAGS) -o $(BUILD_DIR)/known_test tests/known_test.m
	$(BUILD_DIR)/known_test $(if $(OUT),"$(OUT)")

# The line about stutters after a game: make stutter-test
stutter-test: | $(BUILD_DIR)
	$(CC) -fobjc-arc -O1 -Wno-unused-function -mmacosx-version-min=15.0 $(LDFLAGS) -o $(BUILD_DIR)/stutter_test tests/stutter_test.m
	$(BUILD_DIR)/stutter_test

# What a problem report keeps of logs and crashes, in a folder of its own: make report-test
report-test: | $(BUILD_DIR)
	$(CC) -fobjc-arc -O1 -Wno-unused-function -mmacosx-version-min=15.0 $(LDFLAGS) -o $(BUILD_DIR)/report_test tests/report_test.m
	$(BUILD_DIR)/report_test

# 0.5.7 features: external APFS prefix, per-game DLL overrides, companion eligibility
v057-test: | $(BUILD_DIR)
	$(CC) -fobjc-arc -O1 -Wno-unused-function -mmacosx-version-min=15.0 $(LDFLAGS) -o $(BUILD_DIR)/v057_test tests/v057_test.m
	$(BUILD_DIR)/v057_test

# Controller classification, caption states, registry commands and prefix stamp migration: make controller-test
controller-test: | $(BUILD_DIR)
	$(CC) -fobjc-arc -O1 -Wno-unused-function -mmacosx-version-min=15.0 $(LDFLAGS) -o $(BUILD_DIR)/controller_test tests/controller_test.m
	$(BUILD_DIR)/controller_test

# The choice of an older driver, in a folder of its own: make drivers-test [GET=1 to try the real download too]
drivers-test: | $(BUILD_DIR)
	$(CC) -fobjc-arc -O1 -Wno-unused-function -mmacosx-version-min=15.0 $(LDFLAGS) -o $(BUILD_DIR)/drivers_test tests/drivers_test.m
	$(BUILD_DIR)/drivers_test $(GET)

# NivoFG 2x to 4x for D3DMetal games on a moving square, without a game: make fgwarp-test
fgwarp-test: | $(BUILD_DIR)
	$(CC) -fno-objc-arc -O2 -Wall -Werror -mmacosx-version-min=26.0 -Isrc/mako -framework Foundation -framework Metal -framework MetalFX \
		-o $(BUILD_DIR)/fgwarp_test tests/fgwarp_test.m src/mako/d3dm_fgwarp.m src/fgwarp/mtl_fgwarp.m
	$(BUILD_DIR)/fgwarp_test

status-route-test: $(BUILD_DIR)/libnivovk_d3dm_mako.dylib
	clang -fno-objc-arc -O2 -Wall -Werror -mmacosx-version-min=26.0 -dynamiclib -DAS_LIB -framework Metal -framework QuartzCore -framework Foundation -o $(BUILD_DIR)/libvulkan_kosmickrisp_test.dylib tests/status_route_test.m
	clang -fno-objc-arc -O2 -Wall -Werror -mmacosx-version-min=26.0 -framework Metal -framework QuartzCore -framework Foundation -o $(BUILD_DIR)/status_route_test tests/status_route_test.m
	$(BUILD_DIR)/status_route_test $(abspath $(BUILD_DIR))/libnivovk_d3dm_mako.dylib $(abspath $(BUILD_DIR))/libvulkan_kosmickrisp_test.dylib

ux-diag-test: | $(BUILD_DIR)
	$(CC) -fobjc-arc -O1 -Wall -Werror -Wno-unused-function -mmacosx-version-min=15.0 -framework Foundation -o $(BUILD_DIR)/ux_diag_test tests/ux_diag_test.m
	$(BUILD_DIR)/ux_diag_test

# The MetalFX hook with every scaler class of this Mac, FSR 4 on: make mfx-hook-test FSR4_ROOT=<folder of the FSR 4 add-on>
mfx-hook-test: $(BUILD_DIR)/libnivovk_d3dm_mako.dylib $(BUILD_DIR)/libnivovk_fsr4.dylib
	$(CC) -fobjc-arc -O1 -Wall -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal -framework MetalFX -o $(BUILD_DIR)/mfx_hook_test tests/mfx_hook_test.m
	printf 'upscaler=fsr4\n' > $(BUILD_DIR)/mfx_hook_ctrl.txt
	MESA_KK_FSR4=1 FSR4_ROOT="$(FSR4_ROOT)" MESA_KK_FSR4_LIB=$(abspath $(BUILD_DIR))/libnivovk_fsr4.dylib MESA_KK_NR_CTRL=$(abspath $(BUILD_DIR))/mfx_hook_ctrl.txt MESA_KK_FSR4_CTRL=$(abspath $(BUILD_DIR))/mfx_hook_ctrl.txt \
		$(BUILD_DIR)/mfx_hook_test $(abspath $(BUILD_DIR))/libnivovk_d3dm_mako.dylib

# The panel on a phone, in a folder of its own and on the loopback address: make phone-test [OUT=<folder for pictures>]
phone-test: | $(BUILD_DIR)
	$(CC) -fobjc-arc -O1 -Wno-unused-function -mmacosx-version-min=15.0 $(LDFLAGS) $(PHONE_LIBS) -framework WebKit -o $(BUILD_DIR)/phone_test tests/phone_test.m
	$(BUILD_DIR)/phone_test $(if $(OUT),"$(OUT)")

# Bottles, in a folder of its own: make bottles-test [OUT=<folder for pictures>]
bottles-test: | $(BUILD_DIR)
	$(CC) -fobjc-arc -O1 -Wno-unused-function -mmacosx-version-min=15.0 $(LDFLAGS) -o $(BUILD_DIR)/bottles_test tests/bottles_test.m
	$(BUILD_DIR)/bottles_test $(if $(OUT),"$(OUT)")

# Checks that the window tests refuse the real NivoVK folder: make home-test
home-test: | $(BUILD_DIR)
	$(CC) -fobjc-arc -O1 -Wall -Werror -mmacosx-version-min=15.0 -framework Foundation -o $(BUILD_DIR)/home_test tests/home_test.m
	$(BUILD_DIR)/home_test

# Opens both windows on a copy of your settings and checks every control: make ui-test TEST_HOME=<copy> OUT=<folder>
# The tests delete games, stores and add-ons in TEST_HOME. They only run in a copy with a file named .nivovk-test-home.
ui-test: home-test | $(BUILD_DIR)
	@test -n "$(TEST_HOME)" && test -n "$(OUT)" || { echo "Usage: make ui-test TEST_HOME=<copy> OUT=<folder>"; exit 2; }
	$(CC) -fobjc-arc -O1 -Wno-unused-function -mmacosx-version-min=15.0 $(LDFLAGS) -o $(BUILD_DIR)/ui_test tests/ui_test.m
	$(CC) -fobjc-arc -O1 -Wno-unused-function -mmacosx-version-min=15.0 $(LDFLAGS) $(PHONE_LIBS) -o $(BUILD_DIR)/panel_test tests/panel_test.m
	NIVOVK_HOME="$(TEST_HOME)" $(BUILD_DIR)/ui_test "$(OUT)"
	NIVOVK_HOME="$(TEST_HOME)" $(BUILD_DIR)/panel_test "$(OUT)"

clean:
	rm -rf $(BUILD_DIR)
