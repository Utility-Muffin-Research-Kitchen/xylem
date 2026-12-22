# xylem builds in Docker.
#
#   make DEV=1              a development image, out/xylem-BOARD-dev.img
#   make VERSION=0.2        a release image, out/xylem-BOARD.img (clean tree)
#   make VERSION=0.2 NAME=beta2
#                           a named release (VERSION_ID=0.2, VERSION="beta2 (...)")
#   make BOARD=name         another board's: a folder under buildroot/board
#
# The default is a release: VERSION=X.Y is required, the working tree must be
# clean, and there is no SSH key or SSH at boot (checked by
# buildroot/common/post-build.sh). DEV=1 bakes in local/authorized_keys,
# starts dropbear, allows uncommitted changes, and always uses VERSION=dev.
# The root is the same otherwise, and both come from one build folder.
#
# Each board builds into its own folder in the work volume
# (/work/output-BOARD), from buildroot/common and buildroot/board/BOARD
# (scripts/build.sh).
IMAGE := xylem-builder
VOLUME := xylem-work
CACHE_VOLUME := xylem-cache
JOBS :=
LOAD :=
INTERNAL_TOOLCHAIN :=
LIB32_REBUILD :=
BOARD := rgdsplus
DEV :=
CHAIN := mainline
# The channel xylem-update.json names for a release: stable or beta. Only
# `make update` reads it, and it has no default there: a beta made with a
# forgotten CHANNEL=beta would be offered to everyone on stable.
CHANNEL :=
# DEV=1 is a development image; left out, or DEV=0, a release. Anything else
# stops here rather than counting as set.
ifneq ($(filter-out 0 1,$(DEV)),)
$(error DEV=$(DEV): DEV=1 for a development image; leave it out, or DEV=0, for a release)
endif
override DEV := $(filter 1,$(DEV))
# LEAF=1 (the default) includes the Leaf frontend layer; LEAF=0 omits it.
# LEAF_ZIP=path embeds a Leaf zip in a release image (out/xylem-BOARD-leaf.img).
LEAF := 1
ifneq ($(filter-out 0 1,$(LEAF)),)
$(error LEAF=$(LEAF): LEAF=1 includes the Leaf layer (default); LEAF=0 omits it)
endif
ifeq ($(strip $(LEAF)),)
override LEAF := 1
endif
# PORTMASTER=1 (the default) includes the PortMaster floor; PORTMASTER=0 omits
# it. LIB32=1 (the default when PORTMASTER=1) includes the 32-bit library root.
PORTMASTER := 1
ifneq ($(filter-out 0 1,$(PORTMASTER)),)
$(error PORTMASTER=$(PORTMASTER): PORTMASTER=1 includes the PortMaster floor (default); PORTMASTER=0 omits it)
endif
ifeq ($(strip $(PORTMASTER)),)
override PORTMASTER := 1
endif
ifeq ($(origin LIB32),undefined)
LIB32 := $(PORTMASTER)
endif
ifneq ($(filter-out 0 1,$(LIB32)),)
$(error LIB32=$(LIB32): LIB32=1 includes the 32-bit library root (default with PORTMASTER=1); LIB32=0 omits it)
endif
ifeq ($(strip $(LIB32)),)
override LIB32 := $(PORTMASTER)
endif
ifeq ($(PORTMASTER):$(LIB32),0:1)
$(error LIB32=1 requires PORTMASTER=1 (cannot include the 32-bit root without the PortMaster floor))
endif
# A release with the Leaf layer has both: Leaf counts on the floor's Python
# (RAOfflineProxy) and on the 32-bit root (Yabadabadoo, the Saturn default).
# A development image may leave them out to build faster.
ifeq ($(LEAF):$(DEV),1:)
ifneq ($(PORTMASTER):$(LIB32),1:1)
$(error PORTMASTER=$(PORTMASTER) LIB32=$(LIB32): a release with Leaf (LEAF=1) needs PORTMASTER=1 and LIB32=1; use LEAF=0 for one without Leaf, or DEV=1 for a development image)
endif
endif
define _xylem_nl


endef
_xylem_dq := "
_xylem_sq := '
_xylem_bs := $(strip \ )
_xylem_bt := `
LEAF_ZIP :=
ifneq ($(findstring $$,$(value LEAF_ZIP)),)
$(error LEAF_ZIP=$(value LEAF_ZIP): path must not contain quotes or shell characters)
endif
# What /etc/os-release and /etc/xylem/version say: VERSION_ID (VERSION), the
# release name in VERSION / PRETTY_NAME (NAME, defaulting to VERSION), and the
# commit it was built from ("-dirty" with changes that aren't committed).
VERSION :=
NAME :=
ifneq ($(findstring $$,$(value VERSION)),)
$(error VERSION=$(value VERSION): release VERSION must be numbers joined by dots (e.g. VERSION=0.2); run make DEV=1 for a development image)
endif
ifneq ($(findstring $$,$(value NAME)),)
$(error NAME=$(value NAME): NAME must be a single line without quotes or shell characters)
endif
_xylem_leaf_zip_rel :=
ifneq ($(strip $(LEAF_ZIP)),)
ifneq ($(DEV),)
$(error LEAF_ZIP=$(LEAF_ZIP): cannot set LEAF_ZIP with DEV=1 (only a release image carries Leaf))
endif
ifeq ($(LEAF),0)
$(error LEAF_ZIP=$(LEAF_ZIP): cannot set LEAF_ZIP with LEAF=0 (the Leaf layer is omitted))
endif
ifneq ($(filter update,$(MAKECMDGOALS)),)
$(error LEAF_ZIP=$(LEAF_ZIP): an image carrying a Leaf zip cannot be packed as an update; run make update before building with LEAF_ZIP)
endif
# '$' is already checked above via $(value LEAF_ZIP) before expansion.
ifneq ($(findstring $(_xylem_dq),$(LEAF_ZIP))$(findstring $(_xylem_sq),$(LEAF_ZIP))$(findstring $(_xylem_bs),$(LEAF_ZIP))$(findstring $(_xylem_bt),$(LEAF_ZIP))$(findstring $(_xylem_nl),$(LEAF_ZIP)),)
$(error LEAF_ZIP=$(LEAF_ZIP): path must not contain quotes or shell characters)
endif
_xylem_leaf_zip_check := $(shell python3 -c 'import os, sys; r = os.path.realpath(sys.argv[1]); p = os.path.realpath(os.path.join(r, sys.argv[2])); print("missing" if not os.path.isfile(p) else ("ok:" + os.path.relpath(p, r) if p.startswith(r + os.sep) else "outside"))' '$(CURDIR)' '$(LEAF_ZIP)')
ifeq ($(_xylem_leaf_zip_check),missing)
$(error LEAF_ZIP=$(LEAF_ZIP): file does not exist)
endif
ifeq ($(_xylem_leaf_zip_check),outside)
$(error LEAF_ZIP=$(LEAF_ZIP): must be inside this checkout ($(CURDIR)))
endif
ifneq ($(patsubst ok:%,ok,$(_xylem_leaf_zip_check)),ok)
$(error LEAF_ZIP=$(LEAF_ZIP): could not resolve path inside $(CURDIR))
endif
_xylem_leaf_zip_rel := $(patsubst ok:%,%,$(_xylem_leaf_zip_check))
endif
COMMIT := $(shell git rev-parse --short HEAD 2>/dev/null || echo unknown)$(shell test -z "$$(git status --porcelain 2>/dev/null)" || echo -dirty)
_xylem_sp := $(subst ,, )
_xylem_tab := $(subst ,,	)
_xylem_name_raw := $(subst $(_xylem_sp),_,$(subst $(_xylem_tab),_,$(NAME)))

IMAGE_GOALS := all image rebuild linux-rebuild update
BUILDING_IMAGE := $(if $(MAKECMDGOALS),$(filter $(IMAGE_GOALS),$(MAKECMDGOALS)),all)

ifneq ($(DEV),)
ifneq ($(VERSION),)
ifneq ($(VERSION),dev)
$(error VERSION=$(VERSION): cannot set VERSION with DEV=1 (a development image always uses VERSION=dev))
endif
endif
ifneq ($(_xylem_name_raw),)
$(error NAME=$(NAME): cannot set NAME with DEV=1)
endif
override VERSION := dev
else
ifneq ($(VERSION),)
_xylem_bad_ver := $(subst 0,,$(subst 1,,$(subst 2,,$(subst 3,,$(subst 4,,$(subst 5,,$(subst 6,,$(subst 7,,$(subst 8,,$(subst 9,,$(subst .,,$(VERSION))))))))))))
ifneq ($(_xylem_bad_ver)$(filter .%,$(VERSION))$(filter %.,$(VERSION))$(findstring ..,$(VERSION)),)
$(error VERSION=$(VERSION): release VERSION must be numbers joined by dots (e.g. VERSION=0.2); run make DEV=1 for a development image)
endif
endif
ifneq ($(_xylem_name_raw),)
# '$' is already checked above via $(value NAME) before expansion.
ifneq ($(findstring $(_xylem_dq),$(NAME))$(findstring $(_xylem_sq),$(NAME))$(findstring $(_xylem_bs),$(NAME))$(findstring $(_xylem_bt),$(NAME))$(findstring $(_xylem_nl),$(NAME)),)
$(error NAME=$(NAME): NAME must be a single line without quotes or shell characters)
endif
ifeq ($(strip $(NAME)),)
$(error NAME cannot be blank)
endif
endif
ifneq ($(BUILDING_IMAGE),)
ifeq ($(VERSION),)
$(error release build requires VERSION=X.Y (e.g. make VERSION=0.2 or make VERSION=0.2 NAME=beta2); run make DEV=1 for a development image)
endif
ifneq ($(if $(strip $(COMMIT)),$(filter unknown%,$(COMMIT)),empty),)
$(error refusing a release build with unknown git commit ($(COMMIT)); run from a git checkout or use make DEV=1)
endif
ifneq ($(filter %-dirty,$(COMMIT)),)
$(error refusing a release build from a dirty working tree ($(COMMIT)); commit or stash changes, or run make DEV=1)
endif
endif
endif

OUTPUT := /work/output-$(BOARD)
CARD := out/xylem-$(BOARD)$(if $(DEV),-dev,$(if $(strip $(LEAF_ZIP)),-leaf)).img

.PHONY: all builder volume board image rebuild toolchain ccache-stats linux-rebuild bootloader lib32 legal-info shell clean copy-out update channel card-check

all: image

builder:
	docker build -q -t $(IMAGE) docker

# The volumes are created owned by root; the build runs as uid 1000
volume:
	docker volume create $(VOLUME) >/dev/null
	docker volume create $(CACHE_VOLUME) >/dev/null
	docker run --rm -v $(VOLUME):/work -v $(CACHE_VOLUME):/cache --user root $(IMAGE) sh -c '\
		[ "$$(stat -c %u /work)" = 1000 ] || chown 1000:1000 /work; \
		[ "$$(stat -c %u /cache)" = 1000 ] || chown 1000:1000 /cache; \
		mkdir -p /cache/dl /cache/ccache /cache/toolchain /cache/lib32 && chown 1000:1000 /cache/dl /cache/ccache /cache/toolchain /cache/lib32'

board:
	@[ -f buildroot/board/$(BOARD)/$(BOARD).config ] || \
		{ echo "no board '$(BOARD)': buildroot/board has $$(ls buildroot/board | tr '\n' ' ')" >&2; exit 1; }

DOCKER_RUN := docker run --rm -t -e XYLEM_DEV=$(DEV) -e XYLEM_VERSION=$(VERSION) \
	-e XYLEM_NAME='$(or $(NAME),$(VERSION))' -e XYLEM_COMMIT=$(COMMIT) \
	-e XYLEM_LEAF=$(LEAF) -e XYLEM_LEAF_ZIP='$(_xylem_leaf_zip_rel)' \
	-e XYLEM_PORTMASTER=$(PORTMASTER) -e XYLEM_LIB32=$(LIB32) -e XYLEM_LIB32_REBUILD=$(LIB32_REBUILD) \
	-e XYLEM_JOBS=$(JOBS) -e XYLEM_LOAD=$(LOAD) -e XYLEM_INTERNAL_TOOLCHAIN=$(INTERNAL_TOOLCHAIN) \
	-e XYLEM_BUILDER_ID="$$(docker image inspect -f '{{join .RootFS.Layers ","}}' $(IMAGE) 2>/dev/null || true)" \
	-e BR2_DL_DIR=/cache/dl \
	-e BR2_CCACHE_DIR=/cache/ccache -e BR_CACHE_DIR=/cache/ccache -e CCACHE_DIR=/cache/ccache \
	-e "CCACHE_COMPILERCHECK=/src/scripts/ccache-compilercheck.sh %compiler%" -e CCACHE_NOHASHDIR=1 \
	$(if $(DEV),,$(if $(and $(filter-out dev,$(VERSION)),$(strip $(VERSION))),-e CCACHE_RECACHE=1)) \
	-v $(CURDIR):/src:ro -v $(VOLUME):/work -v $(CACHE_VOLUME):/cache $(IMAGE)

# The card image: the base system, kernel and device tree, with the board's
# committed bootloader (make bootloader builds it again).
image: board builder volume
	$(DOCKER_RUN) sh /src/scripts/build.sh $(BOARD)
	$(MAKE) copy-out
	@if [ -n "$(DEV)" ]; then \
		echo "$(CARD): a development image, with your key in it. Not for anyone else."; \
	else \
		echo "$(CARD): a release, with no SSH key and no SSH at boot. For an image you can log in to: make DEV=1"; \
	fi

# Prebuild the bare external aarch64 toolchain in /cache/toolchain.
toolchain: builder volume
	$(DOCKER_RUN) sh /src/scripts/toolchain.sh

ccache-stats: builder volume
	$(DOCKER_RUN) sh -c '\
		cc=$$(find /work -maxdepth 4 -path "*/host/bin/ccache" 2>/dev/null | head -1); \
		if [ -n "$$cc" ]; then "$$cc" -s; else echo "ccache-stats: no built ccache binary in $(VOLUME) yet"; fi; \
		du -sh /cache/dl /cache/ccache /cache/toolchain /cache/lib32 2>/dev/null || true'

# The kernel again from its source. build.sh already rebuilds it when its
# patches, config or device tree change; this is for anything else.
linux-rebuild: board builder volume
	$(DOCKER_RUN) sh /src/scripts/build.sh $(BOARD) linux-dirclean all
	$(MAKE) copy-out

# The board's bootloader: U-Boot's SPL flow (idbloader.img + u-boot.itb) with
# Rockchip's prebuilt DDR init and BL31 from rkbin, and the patches its
# u-boot/series names. See scripts/build-bootloader.sh. Built in the volume,
# then copied out to the board's folder, where it is committed.
bootloader: board builder volume
	$(DOCKER_RUN) sh /src/scripts/build-bootloader.sh $(BOARD)
	mkdir -p buildroot/board/$(BOARD)/bootloader
	docker run --rm -v $(VOLUME):/work -v $(CURDIR)/buildroot/board/$(BOARD)/bootloader:/out \
		--user root $(IMAGE) sh -c 'cp /work/bootloader-$(BOARD)/out/idbloader.img /work/bootloader-$(BOARD)/out/u-boot.itb /out/ && \
		chown $(shell id -u):$(shell id -g) /out/idbloader.img /out/u-boot.itb'
	@ls -l buildroot/board/$(BOARD)/bootloader/

# The 32-bit library root (scripts/build-lib32.sh): its own Buildroot output
# (/work/output-lib32), packed into images/lib32.tar for post-build.sh when
# LIB32=1.
lib32: builder volume
	$(DOCKER_RUN) sh /src/scripts/build-lib32.sh

# Legal info and corresponding source archives for BOARD (plus out/legal-info-lib32
# when LIB32=1). Merges cached toolchain SDK legal-info when using the
# prebuilt external toolchain.
legal-info: board builder volume
	$(DOCKER_RUN) sh /src/scripts/legal-info.sh $(BOARD)
	mkdir -p out
	docker run --rm -v $(VOLUME):/work -v $(CURDIR)/out:/out --user root $(IMAGE) sh -c '\
		set -e; \
		copy_dir() { \
			rm -rf "$$2.part"; cp -a "$$1" "$$2.part"; \
			chown -R $(shell id -u):$(shell id -g) "$$2.part"; \
			rm -rf "$$2"; mv "$$2.part" "$$2"; \
		}; \
		copy_dir /work/legal-info-stage-$(BOARD) /out/legal-info-$(BOARD); \
		if [ -d /work/legal-info-stage-lib32 ]; then \
			copy_dir /work/legal-info-stage-lib32 /out/legal-info-lib32; \
		fi'
	@echo "legal-info: wrote out/legal-info-$(BOARD)$(if $(filter 1,$(LIB32)), and out/legal-info-lib32)"

shell: builder volume
	docker run --rm -it -v $(CURDIR):/src:ro -v $(VOLUME):/work $(IMAGE) bash

# Copy the card image out and check it arrived whole. The image is sparse, and
# a sparse cp through the Docker bind mount fails partway ("error deallocating:
# Invalid argument"), which once left a truncated card image. So copy it dense,
# to a temporary name, compare checksums, and only then rename it.
#
# The name comes from the build, not from DEV here: the stamp build.sh writes
# beside the image says whether its root is a development one (out/...-dev.img)
# or a release (out/xylem-BOARD.img). So `make DEV=1` then a plain
# `make copy-out` still names the development image as one.
copy-out:
	mkdir -p out
	@docker run --rm -v $(VOLUME):/work -v $(CURDIR)/out:/out --user root $(IMAGE) sh -c '\
		set -e; \
		case $$(cat $(OUTPUT)/images/xylem-variant 2>/dev/null) in \
		dev) card=out/xylem-$(BOARD)-dev.img ;; \
		release-leaf) card=out/xylem-$(BOARD)-leaf.img ;; \
		release) card=out/xylem-$(BOARD).img ;; \
		*) echo "copy-out: $(OUTPUT)/images has no xylem-variant stamp: the last build did not make the card image; build it again (make DEV=1 or make VERSION=X.Y)" >&2; exit 1 ;; \
		esac; \
		rm -f /$$card /$$card.part; \
		cp --sparse=never $(OUTPUT)/images/sdcard.img /$$card.part; sync; \
		want=$$(sha256sum < $(OUTPUT)/images/sdcard.img); got=$$(sha256sum < /$$card.part); \
		[ "$$want" = "$$got" ] || { echo "copy-out: the card image came out different, not using it" >&2; exit 1; }; \
		chown $(shell id -u):$(shell id -g) /$$card.part; mv /$$card.part /$$card; \
		echo "$$card" > /out/.copied'
	@ls -l $$(cat out/.copied) && rm -f out/.copied

# Everything again from what's in the repository. scripts/build.sh notices
# most changed inputs by itself (the kernel's patches, config and device tree,
# the busybox fragment, boot.cmd, our own packages). It doesn't notice a
# Buildroot option turned on or off for a package that is already built, and
# Buildroot never deletes files from the root that an overlay no longer has.
# After either, or when in doubt, this drops the board's build and keeps the
# downloads and Buildroot itself.
rebuild: board builder volume
	docker run --rm -v $(VOLUME):/work $(IMAGE) rm -rf $(OUTPUT)
	$(MAKE) image

# The update file beside the release card (scripts/update-pack.sh), from the
# last release build: out/xylem-BOARD-CHAIN-VERSION.xup, checked against the
# volume's copy as copy-out checks the card. Removes earlier .xup files for the
# same BOARD and CHAIN from out/ and the volume. Refuses DEV=1 / version=dev builds
# and images carrying a Leaf zip (run make update before building with LEAF_ZIP).
#
# Beside it, out/xylem-update.json: the release manifest a frontend looks for on
# GitHub (scripts/update-json.py), over every update file of this version, build
# and name in out/. So run it for each board and CHAIN of a release, from one
# checkout and with the same CHANNEL (stable or beta; it stops without one),
# then attach the .xup files and the JSON.
# When this OS needs a newer Leaf, commit that version, alone on one line, as
# buildroot/common/min-leaf-version.
update: channel board builder volume
	@if [ -n "$(DEV)" ]; then \
		echo "update: DEV=1 builds aren't updates" >&2; exit 1; \
	fi
	mkdir -p out
	docker run --rm -e XYLEM_VERSION=$(VERSION) \
		-v $(CURDIR):/src:ro -v $(VOLUME):/work -v $(CURDIR)/out:/out --user root $(IMAGE) \
		sh /src/scripts/update-out.sh $(OUTPUT) $(BOARD) $(CHAIN) $(shell id -u):$(shell id -g) $(CHANNEL)

channel:
	@case '$(CHANNEL)' in \
	stable|beta) ;; \
	*) echo "update: CHANNEL=$(CHANNEL): say CHANNEL=stable or CHANNEL=beta" >&2; exit 1 ;; \
	esac

# The card in out/ read back as the boot will read it, with the build's own
# tools (scripts/card-check.py): the partition table, the boot loader, the
# boot scripts against the card, the root and the data partition.
card-check: board builder volume
	@docker run --rm -v $(CURDIR):/src:ro -v $(VOLUME):/work $(IMAGE) sh -c '\
		PATH=$(OUTPUT)/host/bin:$(OUTPUT)/host/sbin:$$PATH \
		python3 -I /src/scripts/card-check.py /src/$(CARD) /src/buildroot/board/$(BOARD)'

# Keep $(CACHE_VOLUME) (xylem-cache: downloads, ccache, and prebuilt toolchain)
# across `make clean` so clean rebuilds stay fast; remove it explicitly with
# `docker volume rm $(CACHE_VOLUME)` when needed.
clean:
	docker volume rm $(VOLUME) 2>/dev/null || true
	rm -rf out
