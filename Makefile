# Build and render Ember's examples.  `make help` lists the targets.
#
#   make                build every examples/*.cu into out/NAME
#   make render         build them, then render frame 0 of each to out/NAME.png (+ out/NAME.exr)
#   make NAME           build and render one example, e.g. `make teapot`
#   make check          the smoke test, examples/check.sh (rebuilds everything)
#
# Options: CPU=1 (build with --cpu into out/cpu/), ARCH=sm_XX, SIZE=WxH, SPP=N, RENDER_FLAGS="--denoiser oidn ...".
# A binary is rebuilt when its Scene, a header or bin/ember-build changes; an image is rendered again when its binary
# changes, so after changing SIZE or SPP run `make clean-renders` first.  `make -j` builds in parallel.

EXAMPLES := $(basename $(notdir $(wildcard examples/*.cu)))
SIZE ?= 640x360
SPP ?= 64
RENDER_FLAGS ?=

ifeq ($(CPU),1)
OUT := out/cpu
BUILD_FLAGS := --cpu
else
OUT := out
BUILD_FLAGS := $(if $(ARCH),--arch $(ARCH))
endif

DEPS := bin/ember-build $(shell find include/ember -type f)
BINS := $(addprefix $(OUT)/,$(EXAMPLES))
PNGS := $(addsuffix .png,$(BINS))

.PHONY: all render check clean clean-renders help $(EXAMPLES)

all: $(BINS)

render: $(PNGS)

$(EXAMPLES): %: $(OUT)/%.png

$(BINS): $(OUT)/%: examples/%.cu $(DEPS) | $(OUT)
	bin/ember-build $< -o $@ $(BUILD_FLAGS) > $@.build.log 2>&1 || { cat $@.build.log; exit 1; }

$(PNGS): $(OUT)/%.png: $(OUT)/%
	./$< --still 0 --size $(SIZE) --spp $(SPP) $(RENDER_FLAGS) --out $@ --hdr $(OUT)/$*.exr

$(OUT):
	mkdir -p $@

check:
	ARCH=$(ARCH) examples/check.sh

clean-renders:
	rm -f $(PNGS) $(addsuffix .exr,$(BINS))

clean: clean-renders
	rm -f $(BINS) $(addsuffix .build.log,$(BINS))

help:
	@echo "make [all|render|check|clean|clean-renders|NAME] [CPU=1] [ARCH=sm_XX] [SIZE=$(SIZE)] [SPP=$(SPP)] [RENDER_FLAGS=...]"
	@echo "examples: $(EXAMPLES)"
