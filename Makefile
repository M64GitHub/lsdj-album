# lsdj-album: LSDj songs -> stand-alone Game Boy ROM with logo and visualizer
# SPDX-License-Identifier: GPL-2.0-or-later
#
#   make SAVE=path/to/lsdj         record all songs, build $(NAME).gb
#   make SAVE=... run              ...and open it (macOS: SameBoy)
#   make SAVE=... songs            list the songs in the save
#   make SAVE=... info SLOT=3      song structure + where its HFF commands are
#   make SAVE=... ONLY=3 LENGTH=240 NAME=song3   one song, cut after 240 s
#   make SAVE=... LENGTH="142 180"    each song its own length (album order)
#   make SAVE=... demo             docs/screenshot.png + docs/demo.gif (headless)
#   make SAVE=... prof             CPU time per routine in each scene (headless)
#   make SAVE=... timing           music timing in each scene against LSDj's own
#   make SAVE=... bare             NAME-bare.gb: the first song alone, no graphics
#   make SAVE=... SCENE=sunset     start in another scene (1-5 or classic scope
#                                  spectrum sunset cracktro); B switches live
#   make SAVE=... AUTOSCENE=30     change scene every 30 s (SELECT toggles)
#   make SAVE=... AUTOSCENE=8 AUTOSTART=0   ... every 8 s, but only after SELECT
#   make SAVE=... SCROLLTEXT="HELLO WORLD"   text of the CRACKTRO scroller
#   make SAVE=... LOGOGRAD="20:1 38:2"   logo bands: colour 3 darker from those lines on
#   make ROM=lsdj.gb SAVES="a.sav:SONG1 b.sav:SONG2"   working songs of several saves
#   make CONFIG=config-other.mk    settings from another file than config.mk
#   make clean
#
# SAVE is your LSDj ROM + save without extension: path/to/lsdj means
# path/to/lsdj.gb and path/to/lsdj.sav; ROM=path/to/lsdj.gb records with
# another LSDj. SAVES instead takes the working song of each save (e.g. fresh
# swm2lsdj conversions) and packs them into slots (tools/lsdj_pack.py); it
# needs ROM. Put your settings in config.mk (see config.mk.example) instead of
# typing them every time; one file per album with CONFIG.
#
# Songs must end with an HFF command, or set LENGTH: seconds for every song, or
# a list with one value per song in album order (the last one also for any
# songs after it). Changing ROM, the save(s), SKIP, ONLY or LENGTH records the
# songs again.

CONFIG  ?= config.mk
-include $(CONFIG)
ifneq ($(CONFIG),config.mk)
  ifeq ($(wildcard $(CONFIG)),)
    $(error CONFIG=$(CONFIG): no such file)
  endif
endif

SAVE    ?=
SAVES   ?=
ROM     ?= $(if $(strip $(SAVES)),,$(SAVE).gb)
SKIP    ?=
ONLY    ?=
LENGTH  ?=
NAME    ?= album
TITLE   ?= LSDJ ALBUM
LOGO    ?= assets/logo.png
LSDPACK ?= lsdpack
SCENE   ?= 1
AUTOSCENE ?= 0
AUTOSTART ?= 1
SCROLLTEXT ?=
LOGOGRAD ?=
DEBUG   ?= 0

ifneq ($(filter-out clean lsdpack gbshot gbprof,$(or $(MAKECMDGOALS),all)),)
  ifeq ($(strip $(SAVE)$(SAVES)),)
    $(error Set SAVE=path/to/lsdj (your LSDj ROM and save, without .gb/.sav) or SAVES, on the command line or in config.mk)
  endif
  ifeq ($(strip $(ROM)),)
    $(error SAVES needs ROM=path/to/lsdj.gb (the LSDj to record with))
  endif
endif
# the save lsdpack records: SAVE's, or one packed from SAVES' working songs
SAVE_FILES := $(if $(strip $(SAVES)),$(foreach s,$(SAVES),$(firstword $(subst :, ,$(s)))),$(SAVE).sav)

ALL_SLOTS := $(shell seq 1 32)
ifneq ($(ONLY),)
  SKIP := $(filter-out $(ONLY),$(ALL_SLOTS))
endif
# lsdpack records every song for the longest LENGTH; timedpack cuts each to its own
LENGTH_MAX := $(if $(strip $(LENGTH)),$(shell printf '%s\n' $(LENGTH) | sort -n | tail -1))
FLAGS   := -d -t $(if $(LENGTH_MAX),-l $(LENGTH_MAX))
W       := work/$(NAME)
ALBUM_SAV := $(if $(strip $(SAVES)),$(W)/album.sav,$(SAVE).sav)
GEN     := $(W)/gfx_const.inc $(W)/gfx_data.inc $(W)/tables.inc
LSDPACK_BIN := $(LSDPACK)/build/lsdpack
GBSHOT  := tools/gbshot/gbshot
GBPROF  := tools/gbshot/gbprof
GAMBATTE := $(LSDPACK)/libgambatte

all: $(NAME).gb

$(NAME).gb: $(W)/main.o $(W)/scenes.o $(W)/timedplay.o $(W)/viz.o $(W)/songs.o $(W)/names.o
	rgblink -o $@ -m $(NAME).map -n $(NAME).sym $^
	rgbfix -v -m 0x19 -p 0xFF -t "$(TITLE)" $@

# --- lsdpack (git submodule); rebuilt when its sources change ---
LSDPACK_SRC := $(wildcard $(LSDPACK)/*.cpp $(LSDPACK)/*.h $(LSDPACK)/rules/*.cpp $(LSDPACK)/rules/*.h \
                          $(LSDPACK)/libgambatte/src/*.cpp $(LSDPACK)/libgambatte/src/*.h)
lsdpack: $(LSDPACK_BIN)
$(LSDPACK_BIN): $(LSDPACK_SRC)
	@test -f $(LSDPACK)/CMakeLists.txt || { echo "lsdpack missing: run git submodule update --init"; exit 1; }
	test -f $(LSDPACK)/build/CMakeCache.txt || cmake -S $(LSDPACK) -B $(LSDPACK)/build -DCMAKE_BUILD_TYPE=Release
	cmake --build $(LSDPACK)/build --target lsdpack
	touch $@

# --- graphics from the logo (again when LOGO names another file), lookup tables ---
$(W)/gfx_const.inc $(W)/gfx_data.inc: $(LOGO) $(W)/logo.txt tools/mkgfx.py
	python3 -I tools/mkgfx.py "$(LOGO)" $(W)
$(W)/logo.txt: FORCE
	@mkdir -p $(W)
	@echo "$(LOGO)" | cmp -s - $@ || echo "$(LOGO)" > $@
$(W)/tables.inc: tools/mktables.py
	@mkdir -p $(W)
	python3 -I tools/mktables.py $(W)

# --- scene settings: rewritten only when they change ---
$(W)/config.inc: FORCE
	mkdir -p $(W)
	python3 -I tools/mkconfig.py $@ "$(SCENE)" "$(AUTOSCENE)" "$(DEBUG)" "$(SCROLLTEXT)" "$(LOGOGRAD)" "$(AUTOSTART)"
FORCE:

# --- record the songs: every register write LSDj makes, with its CPU cycle
# (lsdpack -r, on copies: its emulator writes the .sav back); again when ROM,
# the save(s), SKIP, ONLY or LENGTH change, or lsdpack does. Then pack them for
# timedplay.s, which writes them at LSDj's times (tools/timedpack.py) ---
$(W)/source.txt: FORCE
	@mkdir -p $(W)
	@printf '%s\n' "$(ROM)" "$(SAVE)" "$(SAVES)" "$(SKIP)" "$(LENGTH)" | cmp -s - $@ || \
	 printf '%s\n' "$(ROM)" "$(SAVE)" "$(SAVES)" "$(SKIP)" "$(LENGTH)" > $@
$(W)/album.sav: $(SAVE_FILES) $(W)/source.txt tools/lsdj_pack.py
	rm -f $@
	python3 -I tools/lsdj_pack.py $@ $(SAVES)
$(W)/raw/songs.stamp: $(ROM) $(ALBUM_SAV) $(W)/source.txt tools/mknames.py tools/lsdj_drop.py $(LSDPACK_BIN)
	rm -rf $(W)/raw $(W)/names.* && mkdir -p $(W)/raw
	cp "$(ROM)" $(W)/raw/songs.gb
	python3 -I tools/lsdj_drop.py "$(ALBUM_SAV)" $(W)/raw/songs.sav $(SKIP)
	python3 -I tools/mknames.py $(W)/raw/songs.sav $(W)/names.asm
	cd $(W)/raw && "$(abspath $(LSDPACK_BIN))" -r $(FLAGS) songs.gb
	touch $@
$(W)/songs.asm: $(W)/raw/songs.stamp tools/timedpack.py
	python3 -I tools/timedpack.py $(if $(strip $(LENGTH)),--lengths "$(strip $(LENGTH))") $(TPFLAGS) --predict $(W)/songs.pred $@ $(W)/raw/songs-*.txt

$(W)/songs.o: $(W)/songs.asm
	rgbasm -o $@ $<
$(W)/names.o: $(W)/songs.asm $(GEN)
	rgbasm -I $(W) -o $@ $(W)/names.asm
$(W)/timedplay.o: timedplay.s | $(W)/songs.asm
	rgbasm -Wall -D TP_ALBUM -o $@ $<
$(W)/viz.o: viz.s
	rgbasm -Wall -o $@ $<
$(W)/main.o: main.s ui.inc $(GEN) $(W)/config.inc | $(W)/songs.asm
	rgbasm -Wall -I $(W) -o $@ $<
$(W)/scenes.o: scenes.s ui.inc $(GEN) $(W)/config.inc | $(W)/songs.asm
	rgbasm -Wall -I $(W) -o $@ $<

# the songs alone (tools/timedtest.s, no graphics): the player against LSDj by ear
bare: $(NAME)-bare.gb
$(NAME)-bare.gb: tools/timedtest.s timedplay.s $(W)/songs.o
	rgbasm -Wall -o $(W)/timedtest.o tools/timedtest.s
	rgbasm -Wall -o $(W)/timedplay-bare.o timedplay.s
	rgblink -o $@ $(W)/timedtest.o $(W)/timedplay-bare.o $(W)/songs.o
	rgbfix -v -m 0x19 -p 0xFF -t "$(TITLE)" $@

run: $(NAME).gb
	open -a SameBoy $(NAME).gb

songs: $(if $(strip $(SAVES)),$(ALBUM_SAV))
	@python3 -I tools/lsdj_songs.py "$(ALBUM_SAV)"

info: $(if $(strip $(SAVES)),$(ALBUM_SAV))
	@python3 -I tools/lsdj_song_info.py "$(ALBUM_SAV)" $(SLOT)

# --- headless test runner (Gambatte from the lsdpack submodule) ---
gbshot: $(GBSHOT)
$(GBSHOT): tools/gbshot/gbshot.cpp | $(LSDPACK_BIN)
	c++ -std=c++14 -O2 -w -DHAVE_STDINT_H -I$(GAMBATTE)/common -I$(GAMBATTE)/include \
	    -I$(GAMBATTE)/src -I$(GAMBATTE)/src/mem -o $@ $< $(wildcard $(GAMBATTE)/src/*.cpp) \
	    $(GAMBATTE)/src/file/file.cpp $(wildcard $(GAMBATTE)/src/mem/*.cpp) \
	    $(wildcard $(GAMBATTE)/src/sound/*.cpp) $(wildcard $(GAMBATTE)/src/video/*.cpp) -lz

# profiler (development): Gambatte with a patched cpu.cpp, see tools/gbshot/gbprof.cpp
gbprof: $(GBPROF)
$(GBPROF): tools/gbshot/gbprof.cpp tools/gbshot/patch_cpu.py | $(LSDPACK_BIN)
	mkdir -p work
	python3 -I tools/gbshot/patch_cpu.py $(GAMBATTE)/src/cpu.cpp work/cpu_prof.cpp
	c++ -std=c++14 -O2 -w -DHAVE_STDINT_H -I$(GAMBATTE)/common -I$(GAMBATTE)/include \
	    -I$(GAMBATTE)/src -I$(GAMBATTE)/src/mem -o $@ $< work/cpu_prof.cpp \
	    $(filter-out %/cpu.cpp,$(wildcard $(GAMBATTE)/src/*.cpp)) $(GAMBATTE)/src/file/file.cpp \
	    $(wildcard $(GAMBATTE)/src/mem/*.cpp) $(wildcard $(GAMBATTE)/src/sound/*.cpp) \
	    $(wildcard $(GAMBATTE)/src/video/*.cpp) -lz

# each scene for ~5 s (B moves on every 400 frames): where the CPU time goes;
# MainLoop is the idle time (its halt)
prof: $(NAME).gb $(GBPROF)
	@for i in 0 1 2 3 4; do \
	    b=""; k=1; while [ $$k -le $$i ]; do b="$$b B:$$((k * 400))"; k=$$((k + 1)); done; \
	    $(GBPROF) $(NAME).gb $$((i * 400 + 385)) $$((i * 400 + 60)) $$((i * 400 + 380)) $$b > $(W)/prof$$i.txt; \
	    echo "--- scene $$((i + 1))"; python3 -I tools/gbshot/profreport.py $(W)/prof$$i.txt $(NAME).sym 320 $${TOP:-8}; \
	done

# frames the main loop finished too late, in each scene: the last picture is
# shown again (a hitch in scrolling). SONG=2 SECS=140; PEAKS=1: what they spend
# their time on
drops: $(NAME).gb $(GBPROF)
	@python3 -I tools/gbshot/drops.py $(NAME).gb $(NAME).sym $(or $(SCENE),1) $(or $(SONG),1) $(or $(SECS),60)

# each scene for ~60 s: does the ROM write what LSDj wrote, in order, and how
# far off LSDj's times (tools/gbshot/timing.py)
timing: $(NAME).gb $(GBSHOT)
	@for i in 0 1 2 3 4; do \
	    b=""; k=1; while [ $$k -le $$i ]; do b="$$b B:$$((k * 60))"; k=$$((k + 1)); done; \
	    $(GBSHOT) $(NAME).gb $(W)/timing 3600 - $$b --writes=$(W)/timing$$i.txt > /dev/null; \
	    python3 -I tools/gbshot/timing.py $(W)/timing$$i.txt "scene $$((i + 1))" $(W)/raw/songs-*.txt; \
	done

# the packer's cycle model (tools/timedpack.py, class Model) against the bare
# ROM: every write on the predicted M-cycle? (~60 s; FRAMES=n for more)
modelcheck: $(NAME)-bare.gb $(GBSHOT)
	@$(GBSHOT) $(NAME)-bare.gb $(W)/timing $${FRAMES:-3600} - --writes=$(W)/modelcheck.txt > /dev/null
	@python3 -I tools/gbshot/modelcheck.py $(W)/modelcheck.txt $(W)/songs.pred

# README pictures: a screenshot, and a tour of the scenes (each DEMO_SCENE
# frames, B in between; every 2nd frame, 30 fps)
DEMO_START := 420
DEMO_SCENE := 180
DEMO_FRAMES := $(shell seq $(DEMO_START) 2 $$(($(DEMO_START) + 5 * $(DEMO_SCENE) - 2)) | paste -sd, -)
DEMO_KEYS := $(foreach k,1 2 3 4,B:$$(($(DEMO_START) + $(k) * $(DEMO_SCENE))))
demo: $(NAME).gb $(GBSHOT)
	rm -rf $(W)/shots && mkdir -p $(W)/shots docs
	$(GBSHOT) $(NAME).gb $(W)/shots $$(($(DEMO_START) + 5 * $(DEMO_SCENE))) $(DEMO_FRAMES) $(DEMO_KEYS) > /dev/null
	cp $(W)/shots/f$$(printf %05d $$(($(DEMO_START) + 120))).png docs/screenshot.png
	python3 -I tools/gbshot/gif.py docs/demo.gif 2 $(W)/shots/f*.png

clean:
	rm -rf work gen *.gb *.map *.sym

.PHONY: all lsdpack run songs info gbshot gbprof prof drops timing modelcheck bare demo clean FORCE
