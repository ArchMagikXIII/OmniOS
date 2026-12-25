#!/usr/bin/env python3
"""Build a signed repo index and generation manifest for OmniOS releases.

Writes work/repo/index.txt with inline ``<sha256>  <file>.omni`` digests and
an OpenSSL detached signature (index.txt.sig) for `omni update`. It also
builds work/repo/manifest.json with every package's name, version, filename
and SHA256, and signs it (manifest.json.sig) for `omni upgrade`.

The first run also creates the release key pair:
  private: work/keys/omnios-release.pem   (never commit or publish this)
  public:  rootfs-overlay/etc/omni/keys/omnios-release.pub
A copy of the public key is written to work/repo/omnios-release.pub so that
tools/publish-repo.sh uploads it with the manifest.

Usage:
  ./tools/make-release-manifest.py             # next generation
  ./tools/make-release-manifest.py --generation 1
  make release-manifest                        # same, via Makefile
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_REPO = ROOT / "work/repo"
DEFAULT_KEY = ROOT / "work/keys/omnios-release.pem"
DEFAULT_PUB = ROOT / "rootfs-overlay/etc/omni/keys/omnios-release.pub"
PUB_NAME = "omnios-release.pub"


def fail(message: str) -> None:
    print(f"release-manifest: {message}", file=sys.stderr)
    raise SystemExit(1)


def run(cmd: list[str], *, input_text: str | None = None) -> str:
    proc = subprocess.run(
        cmd, input=input_text, capture_output=True, text=True, check=False
    )
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout).strip()
        fail(f"{cmd[0]} failed: {detail}")
    return proc.stdout


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def ensure_key(private: Path, public: Path) -> None:
    if not shutil.which("openssl"):
        fail("openssl is required to create or use the signing key")
    if not private.is_file():
        if public.is_file():
            fail(
                f"missing private key {private} but public key {public} exists; "
                "restore the private key, or remove the public key to rotate keys"
            )
        private.parent.mkdir(parents=True, exist_ok=True)
        os.chmod(private.parent, 0o700)
        print(f"==> creating release signing key {private}")
        run([
            "openssl", "genpkey", "-algorithm", "RSA",
            "-pkeyopt", "rsa_keygen_bits:4096",
            "-out", str(private),
        ])
        os.chmod(private, 0o600)
    if not public.is_file():
        public.parent.mkdir(parents=True, exist_ok=True)
        print(f"==> deriving public key {public}")
        run(["openssl", "pkey", "-in", str(private), "-pubout", "-out", str(public)])
    os.chmod(public, 0o644)


def read_pkginfo(pkg: Path) -> dict[str, str]:
    """Read name/version from .PKGINFO inside a .omni (tar+zstd) archive."""
    for cmd in (
        ["tar", "--zstd", "-xOf", str(pkg), "./.PKGINFO"],
        ["bash", "-c", 'zstd -dc "$1" | tar -xOf - ./.PKGINFO', "_", str(pkg)],
    ):
        proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if proc.returncode != 0 or not proc.stdout.strip():
            continue
        info: dict[str, str] = {}
        for line in proc.stdout.splitlines():
            if "=" not in line:
                continue
            key, value = line.split("=", 1)
            info[key.strip()] = value.strip()
        if info.get("pkgname") and info.get("pkgver"):
            return {"name": info["pkgname"], "version": info["pkgver"]}
    fail(f"cannot read .PKGINFO from {pkg}")


def index_entries(index: Path) -> list[tuple[str, str | None]]:
    """Return (filename, optional index SHA256) pairs from index.txt."""
    entries: list[tuple[str, str | None]] = []
    for raw in index.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) == 1 and parts[0].endswith(".omni"):
            entries.append((parts[0], None))
        elif len(parts) == 2:
            a, b = parts
            if a.endswith(".omni") and len(b) == 64:
                entries.append((a, b.lower()))
            elif b.endswith(".omni") and len(a) == 64:
                entries.append((b, a.lower()))
            else:
                fail(f"invalid index.txt line: {raw!r}")
        else:
            fail(f"invalid index.txt line: {raw!r}")
    if not entries:
        fail(f"no packages listed in {index}")
    return entries


def git_commit() -> str:
    proc = subprocess.run(
        ["git", "-C", str(ROOT), "rev-parse", "HEAD"],
        capture_output=True, text=True, check=False,
    )
    if proc.returncode == 0 and proc.stdout.strip():
        return proc.stdout.strip()
    return "unknown"


def versions_value(key: str) -> str:
    env = ROOT / "lfs/versions.env"
    if env.is_file():
        for line in env.read_text(encoding="utf-8").splitlines():
            if line.startswith(f"{key}="):
                return line.split("=", 1)[1].strip()
    return ""


def previous_manifest(repo: Path) -> dict | None:
    path = repo / "manifest.json"
    if not path.is_file():
        return None
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else None
    except (OSError, ValueError):
        fail(f"existing {path} is not valid JSON; remove it or fix it")


def sign_and_verify(path: Path, sig_path: Path, private: Path, public: Path) -> None:
    run([
        "openssl", "dgst", "-sha256", "-sign", str(private),
        "-out", str(sig_path), str(path),
    ])
    verify = subprocess.run(
        ["openssl", "dgst", "-sha256", "-verify", str(public),
         "-signature", str(sig_path), str(path)],
        capture_output=True, text=True, check=False,
    )
    if verify.returncode != 0:
        fail(
            f"signature for {path.name} does not verify with the release public key; "
            "the private and public keys do not match"
        )


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--repo", type=Path, default=DEFAULT_REPO,
                    help=f"package repo directory (default: {DEFAULT_REPO})")
    ap.add_argument("--key", type=Path, default=DEFAULT_KEY,
                    help=f"OpenSSL private key (default: {DEFAULT_KEY})")
    ap.add_argument("--pubkey", type=Path, default=DEFAULT_PUB,
                    help=f"release public key to publish/verify (default: {DEFAULT_PUB})")
    ap.add_argument("--generation", type=int,
                    help="manifest generation (default: previous manifest + 1, or 1)")
    ap.add_argument("--commit", default=git_commit(),
                    help="OmniOS commit recorded in the manifest (default: git HEAD)")
    args = ap.parse_args()

    repo = args.repo.resolve()
    index = repo / "index.txt"
    if not index.is_file():
        fail(f"missing {index}; run `make clean-repo` first")
    if not args.commit.strip():
        fail("--commit cannot be empty")

    prev = previous_manifest(repo)
    if args.generation is not None:
        generation = args.generation
    elif prev is not None and isinstance(prev.get("generation"), int):
        generation = int(prev["generation"]) + 1
    else:
        generation = 1
    if generation < 0:
        fail("--generation must be non-negative")
    if prev is not None and isinstance(prev.get("generation"), int) and generation < prev["generation"]:
        fail(
            f"--generation {generation} is lower than existing manifest generation "
            f"{prev['generation']}"
        )

    packages: list[dict[str, str]] = []
    index_rows: list[tuple[str, str]] = []
    seen: set[str] = set()
    for filename, indexed_sha in index_entries(index):
        pkg = repo / filename
        if not pkg.is_file():
            fail(f"index.txt lists missing file: {filename}")
        digest = sha256_file(pkg)
        if indexed_sha is not None and indexed_sha != digest:
            fail(f"index.txt SHA256 mismatch for {filename}: {indexed_sha} != {digest}")
        meta = read_pkginfo(pkg)
        name, version = meta["name"], meta["version"]
        if not name or not version:
            fail(f"empty package name/version in {filename}")
        if name in seen:
            fail(f"duplicate package name in repo: {name}")
        seen.add(name)
        index_rows.append((filename, digest))
        packages.append({
            "name": name,
            "version": version,
            "file": filename,
            "sha256": digest,
        })
    packages.sort(key=lambda item: item["name"])
    index_rows.sort(key=lambda item: item[0])

    manifest = {
        "generation": generation,
        "omnios_commit": args.commit.strip(),
        "omnipm_pin": versions_value("OMNIPM_COMMIT"),
        "created": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "previous_generation": prev.get("generation") if prev else None,
        "packages": packages,
    }

    ensure_key(args.key, args.pubkey)

    # Signed index for `omni update` (inline SHA256s + detached signature).
    tmp = repo / ".index.txt.tmp"
    tmp.write_text(
        "".join(f"{digest}  {name}\n" for name, digest in index_rows),
        encoding="utf-8",
    )
    os.replace(tmp, index)
    index_sig = repo / "index.txt.sig"
    sign_and_verify(index, index_sig, args.key, args.pubkey)

    # Signed manifest for `omni upgrade`.
    manifest_path = repo / "manifest.json"
    sig_path = repo / "manifest.json.sig"
    tmp = manifest_path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    os.replace(tmp, manifest_path)
    sign_and_verify(manifest_path, sig_path, args.key, args.pubkey)

    pub_copy = repo / PUB_NAME
    shutil.copyfile(args.pubkey, pub_copy)
    os.chmod(pub_copy, 0o644)

    print(f"==> wrote {index} ({len(index_rows)} packages, signed with {index_sig.name})")
    print(f"==> wrote {manifest_path} (generation {generation}, {len(packages)} packages)")
    print(f"==> wrote {sig_path} and {pub_copy}")
    print(f"==> public key: {args.pubkey}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
