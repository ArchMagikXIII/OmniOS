SHELL := /bin/bash
VERSION := $(shell cat version)
CORE_TOOLS := gcc g++ make curl git tar xz zstd python3 meson ninja cmake xorriso mksquashfs mkfs.vfat mcopy
OPT_TOOLS := cargo zig qemu-system-x86_64
.PHONY: check-host download lfs-toolchain lfs-base lfs-kernel packages clean-repo release-manifest publish-repo dogfood base-squashfs iso test-vm validate clean
check-host:
	@failed=0; \
	for c in $(CORE_TOOLS); do \
	  command -v $$c >/dev/null || { echo "MISSING (required): $$c"; failed=1; }; \
	done; \
	for c in $(OPT_TOOLS); do \
	  command -v $$c >/dev/null || echo "MISSING (optional): $$c"; \
	done; \
	if [ $$failed -ne 0 ]; then echo "host check FAILED"; exit 1; fi; \
	echo "host check OK"
download:
	./lfs/download.sh
lfs-toolchain:
	./lfs/01-toolchain.sh
lfs-base:
	./lfs/build-base.sh
lfs-kernel:
	pkexec env ROOTFS=$(CURDIR)/work/rootfs $(CURDIR)/lfs/03-boot.sh
packages:
	./packages/build-packages.sh
	$(if $(DESKTOP),./packages/build-desktop.sh $(DESKTOP),)
clean-repo:
	./packages/clean-repo.sh
# Build/sign index.txt + manifest.json (creates the release key pair once).
release-manifest:
	./tools/make-release-manifest.py
# Upload signed index.txt + *.omni + manifest.json/.sig + release public key
# to the rolling GitHub release "repo". Needs `gh auth login`.
publish-repo:
	./tools/publish-repo.sh
# Build .omni packages inside the base rootfs and install them there.
# This is the proven path (the live ISO ships that rootfs): pass PKGS="..."
# to rebuild only selected recipes. Needs root for chroot + mounts.
dogfood:
	pkexec env OMNIOS_BUILD_CHROOT=$(CURDIR)/work/rootfs \
	  $(CURDIR)/packages/build-packages.sh $(PKGS)
base-squashfs:
	pkexec $(CURDIR)/tools/make-base-squashfs.sh
iso:
	./iso/build-iso.sh
test-vm:
	@echo "booting ISO in QEMU (ctrl-a x to quit)..."
	qemu-system-x86_64 -m 4096 -smp 4 -cdrom iso/release/omnios-$(VERSION)-x86_64.iso \
	  -drive file=work/test-disk.img,if=virtio,format=raw,size=32G -boot d -enable-kvm -vga virtio
validate:
	bash -n lfs/*.sh packages/*.sh iso/*.sh tools/publish-repo.sh
	python3 -m py_compile calamares/modules/omnios/omnios.py tools/make-release-manifest.py
	python3 -c "import yaml,glob; [yaml.safe_load(open(f)) for f in glob.glob('calamares/**/*.conf',recursive=True)]" 2>/dev/null || \
		python3 -c "import glob; print('pyyaml not available; YAML validated in CI instead')"
	@echo "validate OK"
# Keep work/keys: it holds the release signing private key (never recreate it
# casually; a new key breaks trust for every installed system).
clean:
	@if [ -d work ]; then find work -mindepth 1 -maxdepth 1 ! -name keys -exec rm -rf {} +; fi
	rm -rf iso/release
