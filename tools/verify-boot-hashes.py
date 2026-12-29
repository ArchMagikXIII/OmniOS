#!/usr/bin/env python3
"""Verify Limine kernel_path/module_path BLAKE2b hashes match the files.

Catches the "Blake2b hash for URI 'boot():/vmlinuz-X' does not match!"
class of failure BEFORE an ISO/install is committed: a conf that names a
kernel version different from the image it ships, hashes computed over a
different file than the one copied, hashes missing when Secure Boot
requires them, or a conf checksum not enrolled in the signed bootloader.

Modes:
  --conf CONF --root DIR [--efi EFI] [--expect-kernel-version VER]
              [--require-hashes] [--require-enrolled]
  --kernel-image PATH [--expect-kernel-version VER]   (release-string check)

--root is the directory the boot():/ URIs resolve against (the ISO root
for ISO verification, the FAT boot volume for the TUI installer path).
Exit 0 = OK, 1 = mismatch (details on stderr).
"""
import argparse, hashlib, re, sys
from pathlib import Path

fails = []

def fail(msg):
    fails.append(msg)
    print(f"ERROR: {msg}", file=sys.stderr)

def b2(path):
    h = hashlib.blake2b()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

def kernel_release(data: bytes):
    m = re.search(rb"(\d+\.\d+\.\d+(?:-rc\d+)?(?:-[0-9]+)?(?:-[a-z0-9]+)?) \([^)]*\) #1 SMP", data)
    return m.group(1).decode() if m else None

def check_kernel_image(path: Path, expect_version):
    """Filename version (vmlinuz-6.12.8) must prefix the embedded release."""
    data = path.read_bytes()
    rel = kernel_release(data)
    if rel is None:
        fail(f"{path}: cannot extract kernel release string; refusing to trust it")
        return
    m = re.match(r"^vmlinuz-([0-9]+\.[0-9]+\.[0-9]+.*)$", path.name)
    if m and not rel.startswith(m.group(1)):
        fail(f"{path}: filename version {m.group(1)!r} != embedded kernel release {rel!r} "
             f"(stale or mismatched kernel image)")
    if expect_version and path.name.startswith("vmlinuz-") and expect_version not in path.name:
        fail(f"{path}: kernel filename does not contain expected version {expect_version!r}")
    if expect_version and not rel.startswith(expect_version):
        fail(f"{path}: embedded kernel release {rel!r} != expected {expect_version!r}")

URIS = re.compile(r"(kernel_path|module_path):\s*(boot\(\):/[^\s#]+)(?:#([0-9a-fA-F]{128}))?")

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--conf")
    ap.add_argument("--root")
    ap.add_argument("--efi", help="signed Limine EFI to check conf enrolment against")
    ap.add_argument("--expect-kernel-version")
    ap.add_argument("--require-hashes", action="store_true")
    ap.add_argument("--require-enrolled", action="store_true")
    ap.add_argument("--kernel-image")
    a = ap.parse_args()

    if a.kernel_image:
        check_kernel_image(Path(a.kernel_image), a.expect_kernel_version)
    if a.conf:
        if not a.root:
            ap.error("--root is required with --conf")
        conf_path, root = Path(a.conf), Path(a.root)
        conf = conf_path.read_text()
        seen = 0
        for kind, uri, want in URIS.findall(conf):
            seen += 1
            rel = uri.split(":/", 1)[1].lstrip("/")
            target = root / rel
            label = f"boot():/{rel}"
            if not target.is_file():
                fail(f"{conf_path}: {kind} {label} not found under {root}")
                continue
            if want:
                got = b2(target)
                if got.lower() != want.lower():
                    fail(f"{conf_path}: BLAKE2b mismatch for {label}: conf has {want[:16]}... "
                         f"file hashes to {got[:16]}... (the exact boot-time failure this check exists to catch)")
            elif a.require_hashes:
                fail(f"{conf_path}: {kind} {label} has no #blake2b hash but --require-hashes was given")
            if kind == "kernel_path":
                check_kernel_image(target, a.expect_kernel_version)
        if not seen:
            fail(f"{conf_path}: no kernel_path/module_path entries found")
        if a.efi:
            efi = Path(a.efi).read_bytes()
            conf_b2 = b2(conf_path)
            if conf_b2.encode() not in efi and bytes.fromhex(conf_b2) not in efi:
                fail(f"{conf_path}: BLAKE2b {conf_b2} is not enrolled in {a.efi} (limine enroll-config mismatch)")
        elif a.require_enrolled:
            fail("--require-enrolled given but no --efi file to check enrolment in")
    if fails:
        print(f"verify-boot-hashes: {len(fails)} problem(s) found; refusing to build/ship", file=sys.stderr)
        return 1
    print("verify-boot-hashes: OK")
    return 0

if __name__ == "__main__":
    sys.exit(main())

