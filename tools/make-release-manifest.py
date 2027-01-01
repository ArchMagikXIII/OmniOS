#!/usr/bin/env python3
"""Build a signed repo index and generation manifest for OmniOS releases.

Writes work/repo/index.txt with inline ``<sha256>  <file>.omni`` digests and
an OpenSSL detached signature (index.txt.sig) for `omni update`. It also
builds work/repo/manifest.json with every package's name, version, filename
and SHA256 (the release *catalog*), plus the generation fields `omni
upgrade` needs: ``kernel``, ``min_omnipm_version``, ``config_version``, a
per-package ``base`` flag, and explicit ``install``/``remove`` lists.

The manifest is a catalog, NOT the generation package set: a generation
upgrade only upgrades packages already installed on the target, installs
the explicit ``install`` adds, and applies the explicit ``remove`` list.
Base packages (from work/repo/base-packages.tsv) are flagged ``base`` and
are the only packages granted replace/base rights during an upgrade.
Use ``--install NAME`` / ``--remove NAME`` (repeatable) to declare the
adds/removes for the new generation.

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
import re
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
        ["tar", "--zstd", "-xOf", str(pkg), ".PKGINFO"],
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


def base_package_names(repo: Path) -> set[str]:
    """Names of base packages recorded by lfs/base-pkg.sh, if present."""
    tsv = repo / "base-packages.tsv"
    names: set[str] = set()
    if tsv.is_file():
        for line in tsv.read_text(encoding="utf-8", errors="replace").splitlines():
            name = line.split("\t", 1)[0].strip()
            if name:
                names.add(name)
    return names


def omnipm_version() -> str:
    """OmniPM version for min_omnipm_version (sibling checkout preferred)."""
    pinned = versions_value("OMNIPM_VERSION")
    if pinned:
        return pinned
    init = ROOT.parent / "OmniPM" / "omni" / "__init__.py"
    if init.is_file():
        for line in init.read_text(encoding="utf-8", errors="replace").splitlines():
            if line.startswith("__version__"):
                return line.split("=", 1)[1].strip().strip("\"'")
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


def verify_signature(path: Path, sig_path: Path, public: Path) -> None:
    if not public.is_file():
        fail(f"missing public key: {public}")
    if not sig_path.is_file():
        fail(f"missing signature: {sig_path}")
    verify = subprocess.run(
        ["openssl", "dgst", "-sha256", "-verify", str(public),
         "-signature", str(sig_path), str(path)],
        capture_output=True, text=True, check=False,
    )
    if verify.returncode != 0:
        detail = (verify.stderr or verify.stdout).strip()
        fail(
            f"signature for {path.name} does not verify with {public.name}"
            + (f": {detail}" if detail else "")
        )


def check_repo(repo: Path, pubkey: Path) -> int:
    """Verify the signing chain and hashes before a repo publish."""
    index = repo / "index.txt"
    manifest_path = repo / "manifest.json"
    pub_copy = repo / PUB_NAME
    for required in (
        index, manifest_path, repo / "index.txt.sig",
        repo / "manifest.json.sig", pub_copy,
    ):
        if not required.is_file():
            fail(f"missing {required}; run: make release-manifest")
    if pubkey.is_file() and pub_copy.read_bytes() != pubkey.read_bytes():
        fail(f"{pub_copy} does not match {pubkey}; re-run: make release-manifest")
    if not shutil.which("openssl"):
        fail("openssl is required to verify repo signatures")
    verify_signature(index, repo / "index.txt.sig", pub_copy)
    verify_signature(manifest_path, repo / "manifest.json.sig", pub_copy)

    index_hashes: dict[str, str] = {}
    for filename, indexed_sha in index_entries(index):
        if indexed_sha is None:
            fail(f"index.txt entry lacks inline SHA256: {filename}")
        if filename in index_hashes:
            fail(f"duplicate index.txt entry: {filename}")
        pkg = repo / filename
        if not pkg.is_file():
            fail(f"index.txt lists missing file: {filename}")
        digest = sha256_file(pkg)
        if digest != indexed_sha:
            fail(f"index.txt SHA256 mismatch for {filename}: {indexed_sha} != {digest}")
        index_hashes[filename] = digest

    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as e:
        fail(f"invalid {manifest_path}: {e}")
    if not isinstance(manifest, dict):
        fail(f"{manifest_path} must contain a JSON object")
    packages = manifest.get("packages")
    if not isinstance(packages, list):
        fail(f"{manifest_path} is missing the package list")
    manifest_hashes: dict[str, str] = {}
    seen_names: set[str] = set()
    for item in packages:
        if not isinstance(item, dict):
            fail("manifest package entry must be an object")
        name = item.get("name")
        version = item.get("version")
        filename = item.get("file")
        sha = item.get("sha256")
        if not all(isinstance(v, str) and v for v in (name, version, filename, sha)):
            fail("manifest package entry is missing name, version, file or sha256")
        if name in seen_names:
            fail(f"duplicate manifest package name: {name}")
        seen_names.add(name)
        if filename in manifest_hashes:
            fail(f"duplicate manifest package file: {filename}")
        if filename not in index_hashes:
            fail(f"manifest lists {filename} but index.txt does not")
        if sha.lower() != index_hashes[filename]:
            fail(f"manifest SHA256 mismatch for {filename}: {sha} != {index_hashes[filename]}")
        manifest_hashes[filename] = sha.lower()
    missing = sorted(set(index_hashes) - set(manifest_hashes))
    extra = sorted(set(manifest_hashes) - set(index_hashes))
    if missing or extra:
        fail(
            "manifest.json and index.txt list different packages "
            f"(missing from manifest: {missing[:5]}, extra: {extra[:5]})"
        )
    base_names = base_package_names(repo)
    if base_names:
        for item in packages:
            want_base = item["name"] in base_names
            if bool(item.get("base")) != want_base:
                fail(
                    f"manifest base flag for {item['name']} is {item.get('base')!r}, "
                    f"expected {want_base} from base-packages.tsv; "
                    "re-run: make release-manifest"
                )
    install_list = manifest.get("install") or []
    if not isinstance(install_list, list) or not all(
        isinstance(n, str) for n in install_list
    ):
        fail("manifest 'install' must be a list of package names")
    for name in install_list:
        if name not in seen_names:
            fail(f"manifest 'install' lists {name}, which is not in the catalog")
    remove_list = manifest.get("remove") or []
    if not isinstance(remove_list, list) or not all(
        isinstance(n, str) for n in remove_list
    ):
        fail("manifest 'remove' must be a list of package names")
    kernel = manifest.get("kernel")
    if kernel is not None:
        if not isinstance(kernel, dict) or not kernel.get("version") or not kernel.get("package"):
            fail(
                "manifest.json kernel lacks {version, package}; "
                "re-run: make release-manifest"
            )
        _ksha = str(kernel.get("sha256") or "")
        if not re.fullmatch(r"[0-9a-fA-F]{64}", _ksha):
            fail(
                "manifest.json kernel.sha256 is not a 64-hex digest "
                f"({_ksha!r}); OmniPM would reject this manifest. "
                "re-run: make release-manifest"
            )
        # The digest must match the kernel package actually in the repo.
        _kpkg = str(kernel.get("package") or "")
        _expect = None
        for _fn, _dg in index_hashes.items():
            if _fn.startswith(_kpkg + "-"):
                _expect = _dg
                break
        if _expect is not None and _ksha.lower() != _expect:
            fail(f"manifest kernel.sha256 mismatch for {_kpkg}: {_ksha} != {_expect}")
        if _expect is None:
            fail(
                f"manifest kernel package {_kpkg!r} is not in the repo catalog; "
                "re-run: make release-manifest"
            )
    if not str(manifest.get("min_omnipm_version") or "").strip():
        fail(
            "manifest.json lacks min_omnipm_version; re-run: make release-manifest "
            "(needs the sibling ../OmniPM checkout or OMNIPM_VERSION in versions.env)"
        )
    pin = versions_value("OMNIPM_COMMIT")
    if pin and manifest.get("omnipm_pin") != pin:
        fail(
            f"manifest.json omnipm_pin {manifest.get('omnipm_pin')!r} does not match "
            f"lfs/versions.env ({pin}); re-run: make release-manifest"
        )
    head = git_commit()
    if head != "unknown" and manifest.get("omnios_commit") != head:
        fail(
            f"manifest.json omnios_commit {manifest.get('omnios_commit')!r} does not match "
            f"git HEAD ({head}); commit the changes, then re-run: make release-manifest"
        )
    print(
        f"release-manifest: check OK ({len(index_hashes)} packages, "
        f"generation {manifest.get('generation')})"
    )
    return 0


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
    ap.add_argument("--install", action="append", default=[],
                    metavar="NAME",
                    help="package this generation adds to systems (repeatable; "
                         "default: add nothing - upgrades only touch installed packages)")
    ap.add_argument("--remove", action="append", default=[],
                    metavar="NAME",
                    help="package this generation removes from systems on upgrade (repeatable)")
    ap.add_argument("--check", action="store_true",
                    help="verify index, manifest, signatures and hashes without writing")
    args = ap.parse_args()

    repo = args.repo.resolve()
    if args.check:
        return check_repo(repo, args.pubkey.resolve())
    index = repo / "index.txt"
    if not index.is_file():
        fail(f"missing {index}; run `make clean-repo` first")
    if not args.commit.strip():
        fail("--commit cannot be empty")

    prev = previous_manifest(repo)
    prev_gen = (
        prev.get("generation")
        if prev is not None and isinstance(prev.get("generation"), int)
        else None
    )
    if args.generation is not None:
        generation = args.generation
    elif prev_gen is not None:
        generation = int(prev_gen) + 1
    else:
        generation = 1
    if generation < 0:
        fail("--generation must be non-negative")
    if prev_gen is not None and generation < prev_gen:
        fail(
            f"--generation {generation} is lower than existing manifest generation "
            f"{prev_gen}"
        )
    if prev is not None and prev_gen == generation:
        previous_generation = prev.get("previous_generation")
        if previous_generation == generation:
            previous_generation = None
    else:
        previous_generation = prev_gen

    packages: list[dict[str, object]] = []
    index_rows: list[tuple[str, str]] = []
    seen: set[str] = set()
    base_names = base_package_names(repo)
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
            "base": name in base_names,
        })
    packages.sort(key=lambda item: str(item["name"]))
    index_rows.sort(key=lambda item: item[0])

    install_names = sorted(set(args.install))
    remove_names = sorted(set(args.remove))
    for name in install_names:
        if name not in seen:
            fail(f"--install {name} is not in the package catalog")
    overlap = sorted(set(install_names) & set(remove_names))
    if overlap:
        fail(f"package(s) listed in both --install and --remove: {overlap}")

    linux_ver = versions_value("LINUX_VER")
    # Kernel identity: the manifest kernel.sha256 must be a real digest
    # (OmniPM's validator rejects empty strings). Use the digest of the
    # kernel .omni actually in this repo when present; otherwise omit
    # the kernel block entirely (a sha we cannot verify is worse than
    # none - the validator accepts kernel=None).
    kernel_block = None
    if linux_ver:
        # Pick the kernel package this install actually boots. The catalog
        # can carry both kernel-cachyos and kernel-cachyos-rc; the old
        # filename-prefix loop always matched kernel-cachyos first, so a
        # desktop installed with kernel-cachyos-rc refused every generation
        # upgrade ("manifest kernel package kernel-cachyos is not installed").
        _kcands = [
            p for p in packages
            if str(p["name"]).startswith("kernel-") or str(p["name"]) == "linux-omnios"
        ]
        _kinstalled: set[str] = set()
        _inst_path = Path("/var/lib/omni/installed.json")
        if _inst_path.is_file():
            try:
                _inst = json.loads(_inst_path.read_text(encoding="utf-8", errors="replace"))
            except (OSError, ValueError):
                _inst = {}
            if isinstance(_inst, dict):
                _kinstalled = {
                    str(n) for n, e in _inst.items() if isinstance(e, dict)
                }
        _kchosen = None
        _installed_cands = [p for p in _kcands if str(p["name"]) in _kinstalled]
        _running = os.uname().release
        if _installed_cands:
            _pref = "kernel-cachyos-rc" if "-rc" in _running else "kernel-cachyos"
            for p in _installed_cands:
                if str(p["name"]) == _pref:
                    _kchosen = p
                    break
            if _kchosen is None:
                _kchosen = sorted(_installed_cands, key=lambda p: str(p["name"]))[0]
        if _kchosen is None:
            for p in _kcands:
                if str(p["name"]) == "kernel-cachyos":
                    _kchosen = p
                    break
        if _kchosen is None and _kcands:
            _kchosen = sorted(_kcands, key=lambda p: str(p["name"]))[0]
        if _kchosen is not None:
            kernel_block = {
                "version": str(_kchosen["version"]) or linux_ver,
                "package": str(_kchosen["name"]),
                "sha256": str(_kchosen["sha256"]),
            }
    manifest = {
        "generation": generation,
        "omnios_commit": args.commit.strip(),
        "omnipm_pin": versions_value("OMNIPM_COMMIT"),
        "min_omnipm_version": omnipm_version(),
        "config_version": versions_value("CONFIG_VERSION") or "1",
        "created": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "previous_generation": previous_generation,
        "kernel": kernel_block,
        "install": install_names,
        "remove": remove_names,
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
