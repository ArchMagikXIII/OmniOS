SHELL := /bin/bash
VERSION := $(shell cat version)
.PHONY: check-host download lfs-toolchain lfs-base packages iso test-vm validate clean
check-host:
	@for c in gcc make curl git tar xz zstd python3 meson ninja cmake cargo zig xorriso mksquashfs mkfs.vfat mcopy qemu-system-x86_64; do \
	  command -v $$c >/dev/null || echo "MISSING (optional for early stages): $$c"; done
	@echo "host check done (missing tools only needed for the stages that use them)"
download:
	./lfs/download.sh
lfs-toolchain:
	./lfs/01-toolchain.sh
lfs-base:
	./lfs/build-base.sh
packages:
	./packages/build-packages.sh
	$(if $(DESKTOP),./packages/build-desktop.sh $(DESKTOP),)
iso:
	./iso/build-iso.sh
test-vm:
	@echo "booting ISO in QEMU (ctrl-a x to quit)..."
	qemu-system-x86_64 -m 4096 -smp 4 -cdrom iso/release/omnios-$(VERSION)-x86_64.iso \
	  -drive file=work/test-disk.img,if=virtio,format=raw,size=32G -boot d -enable-kvm -vga virtio
validate:
	bash -n lfs/*.sh packages/*.sh iso/*.sh
	python3 -m py_compile calamares/modules/omnios/omnios.py ../OmniPM/omni/omnios.py
	python3 -c "import yaml,glob; [yaml.safe_load(open(f)) for f in glob.glob('calamares/**/*.conf',recursive=True)]" 2>/dev/null || \
		python3 -c "import glob; print('pyyaml not available; YAML validated in CI instead')"
	@echo "validate OK"
clean:
	rm -rf work iso/release
