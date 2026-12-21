"""OmniOS job module: installs the user's choices into the target system.

Runs after unpackfs/fstab/users, before bootloader. It:
  1. copies the offline .omni repo from the live media into the target
     (/opt/omnios/repo) so the installed system can install packages
     offline and /etc/omni/repos.conf points at them;
  2. installs terminal + desktop + WM package groups with the target's
     own `omni` (in a chroot), resolving dependencies from that repo;
  3. plants the default-user MagikOS config (Sway bindings incl. the
     chosen terminal, Fish + Oh-My-Posh Night Owl, wallpapers);
  4. sets the user's shell to Fish;
  5. ensures a Btrfs swapfile when no swap was configured;
  6. enables SDDM (Plymouth services come from the packages themselves);
  7. regenerates the initramfs (dracut, Plymouth module included) and
     installs Limine (BOOTX64.EFI + limine.conf) on the ESP with the
     chosen kernel and initramfs.

Choices arrive via Calamares globalstorage from the terminal and kernel
packagechooser instances. Desktop (MagikOS Sway + Quickshell) and WM
(Sway) are fixed until other desktops are buildable. Keys differ slightly
across Calamares versions, so lookup is deliberately defensive.
"""
import glob
import json
import os
import shutil
import subprocess

import libcalamares


def pretty_name():
    return "Installing OmniOS packages and configuring the system"


def _gs():
    return libcalamares.globalstorage


def _all_keys():
    gs = _gs()
    keys = []
    for getter in (lambda: list(gs.keys()), lambda: gs.keys()):
        try:
            keys = list(getter())
            if keys:
                break
        except Exception:
            pass
    return [str(k) for k in keys]


def _choice(*names, default=None, contains=None):
    gs = _gs()
    for n in names:
        try:
            v = gs.value(n)
        except Exception:
            v = None
        if v:
            return str(v)
    for k in _all_keys():
        if contains and contains in k.lower():
            try:
                v = gs.value(k)
            except Exception:
                v = None
            if v:
                return str(v)
    return default


def _root():
    r = _choice("rootMountPoint", default="/target")
    return r or "/target"


def _run(cmd, root=None, **kw):
    libcalamares.utils.debug("omnios: " + " ".join(cmd))
    return subprocess.run(cmd, capture_output=True, text=True, timeout=1800, **kw)


def _chroot(root, argv):
    env = dict(os.environ)
    env["PATH"] = "/usr/sbin:/usr/bin:/sbin:/bin"
    return _run(["chroot", root] + argv, env=env)


DESKTOP_PACKAGES = {
    "magikos": ["meta-magikos"],
}
WM_PACKAGES = {
    "sway": ["sway"],
}
TERMINALS = ("foot", "kitty", "alacritty")
# stock kernel is compiled into the base by lfs/03-boot.sh (nothing to
# install); cachyos choices install the repacked .omni payloads.
KERNEL_PACKAGES = {
    "cachyos": ["kernel-cachyos"],
    "cachyos-rc": ["kernel-cachyos-rc"],
    "stock": [],
}


def run():
    root = _root()
    gs = _gs()
    terminal = _choice("packagechooser_terminal", "packagechooser-terminal",
                       default="foot", contains="terminal")
    desktop = _choice("packagechooser_desktop", "packagechooser-desktop",
                      default="magikos", contains="desktop")
    wm = _choice("packagechooser_wm", "packagechooser-wm",
                 default="sway", contains="wm")
    kernel = _choice("packagechooser_kernel", "packagechooser-kernel",
                     default="cachyos", contains="kernel")
    if terminal not in TERMINALS:
        terminal = "foot"
    if desktop not in DESKTOP_PACKAGES:
        desktop = "magikos"
    if wm not in WM_PACKAGES:
        wm = "sway"
    if kernel not in KERNEL_PACKAGES:
        kernel = "cachyos"
    username = _choice("username", "userName", "user", contains="user")
    libcalamares.utils.debug(
        f"omnios: choices terminal={terminal} desktop={desktop} wm={wm} kernel={kernel} user={username}")

    # 1. offline repo into target
    live_repo = None
    for cand in ("/run/omnios/repo", "/opt/omnios/repo", "/usr/share/omnios/repo"):
        if os.path.isdir(cand) and glob.glob(os.path.join(cand, "*.omni")):
            live_repo = cand
            break
    if live_repo:
        dest = os.path.join(root, "opt/omnios/repo")
        os.makedirs(dest, exist_ok=True)
        for f in glob.glob(os.path.join(live_repo, "*.omni")) + \
                glob.glob(os.path.join(live_repo, "index.txt")):
            shutil.copy2(f, dest)
        libcalamares.utils.debug(f"omnios: copied offline repo from {live_repo}")

    # 2. install choices with the target's omni
    # Sway -> libinput -> libwacom -> libgudev are runtime deps; list the
    # last two explicitly so prebuilt repos with older metadata still work.
    wanted = ["limine", "pam", "libwacom", "libgudev"]
    wanted += [terminal]
    wanted += KERNEL_PACKAGES[kernel]
    wanted += DESKTOP_PACKAGES[desktop]
    if desktop == "magikos":
        wanted += WM_PACKAGES[wm]
    else:
        wanted += WM_PACKAGES[wm][:0]  # DE carries its own WM; still recorded
    # Deduplicate, keep order
    wanted = list(dict.fromkeys(wanted))
    for pkg in wanted:
        r = _chroot(root, ["/usr/bin/omni", "install", "--yes", pkg])
        libcalamares.utils.debug(f"omnios: omni install {pkg} rc={r.returncode} {r.stdout} {r.stderr}")
        if r.returncode != 0:
            return (f"Failed to install {pkg} with omni",
                    (r.stdout or "") + (r.stderr or ""))

    # 3+4. plant default-user config, set Fish shell + chosen terminal
    if username:
        home = os.path.join(root, "home", username)
        src = os.path.join(root, "usr/share/omnios/default-user")
        if os.path.isdir(src):
            for entry in os.listdir(src):
                s, d = os.path.join(src, entry), os.path.join(home, ".config", entry)
                os.makedirs(os.path.dirname(d), exist_ok=True)
                if os.path.isdir(s):
                    shutil.copytree(s, d, dirs_exist_ok=True)
                else:
                    shutil.copy2(s, d)
            # Sway's Super+Return binding uses the chosen terminal
            bindings = os.path.join(home, ".config/sway/bindings.conf")
            if os.path.isfile(bindings):
                txt = open(bindings, encoding="utf-8", errors="ignore").read()
                for t in TERMINALS:
                    if t != terminal:
                        txt = txt.replace(f"exec {t}\n", f"exec {terminal}\n")
                        txt = txt.replace(f"exec {t} ", f"exec {terminal} ")
                open(bindings, "w", encoding="utf-8").write(txt)
            # Seed the wallpaper folder used by the desktop config.
            wall_src = os.path.join(root, "usr/share/omnios/wallpapers")
            wall_dst = os.path.join(home, "Pictures/Wallpapers")
            if os.path.isdir(wall_src):
                shutil.copytree(wall_src, wall_dst, dirs_exist_ok=True)
        # Files copied by root must belong to the user, not root. Read the
        # target's passwd (the live chroot does not know the new user).
        uid = gid = None
        try:
            with open(os.path.join(root, "etc/passwd"), encoding="utf-8") as fh:
                for line in fh:
                    fields = line.strip().split(":")
                    if len(fields) >= 4 and fields[0] == username:
                        uid, gid = int(fields[2]), int(fields[3])
                        break
        except Exception as exc:
            libcalamares.utils.warning(f"omnios: could not read target passwd: {exc}")
        if uid is None:
            libcalamares.utils.warning(f"omnios: target user {username} not found; home left root-owned")
        elif os.path.isdir(home):
            try:
                for dirpath, dirnames, filenames in os.walk(home):
                    os.lchown(dirpath, uid, gid)
                    for name in dirnames + filenames:
                        os.lchown(os.path.join(dirpath, name), uid, gid)
            except Exception as exc:
                libcalamares.utils.warning(f"omnios: could not chown {home}: {exc}")
        _chroot(root, ["/usr/sbin/usermod", "-s", "/usr/bin/fish", username])

    # 5. Btrfs swapfile fallback (host storage, before chroot services)
    fstab = os.path.join(root, "etc/fstab")
    has_swap = False
    if os.path.isfile(fstab):
        has_swap = any(" swap " in line or "\tswap\t" in line
                       for line in open(fstab, encoding="utf-8", errors="ignore"))
    if not has_swap:
        swapdir = os.path.join(root, "swap")
        os.makedirs(swapdir, exist_ok=True)
        swapfile = os.path.join(swapdir, "swapfile")
        swap_ok = os.path.exists(swapfile) and os.path.getsize(swapfile) > 0
        if not swap_ok:
            # btrfs-progs >= 6.1 creates the file with NOCOW and formats it.
            r = _run(["btrfs", "filesystem", "mkswapfile", "--size", "2G", swapfile])
            if r.returncode == 0 and os.path.exists(swapfile):
                _run(["chmod", "600", swapfile])
                swap_ok = True
            else:
                r = _run(["btrfs", "filesystem", "mkfile", "--size", "2G", swapfile])
                if r.returncode == 0 and os.path.exists(swapfile):
                    _run(["chmod", "600", swapfile])
                    r = _run(["mkswap", swapfile])
                    swap_ok = r.returncode == 0
        if swap_ok:
            with open(fstab, "a", encoding="utf-8") as fh:
                fh.write("/swap/swapfile none swap defaults 0 0\n")
            libcalamares.utils.debug("omnios: created swapfile /swap/swapfile (2G)")
        else:
            libcalamares.utils.warning("omnios: could not create Btrfs swapfile")

    # 6. display manager
    _chroot(root, ["/usr/bin/systemctl", "enable", "sddm.service"])

    # 7. initramfs (for the chosen kernel, explicitly: chroot uname is the
    # live kernel) + boot entry
    kver = _chosen_kver(root, kernel)
    if kver:
        devdir = os.path.join(root, "dev")
        os.makedirs(devdir, exist_ok=True)
        # The base cp lacks xattr support; dracut-install calls cp with
        # --preserve=...,xattr,... and fails. Use a small wrapper that
        # removes xattr from the --preserve list during dracut only.
        wrapdir = os.path.join(root, "tmp/dracut-bin")
        os.makedirs(wrapdir, exist_ok=True)
        cp_wrap = os.path.join(wrapdir, "cp")
        with open(cp_wrap, "w") as fh:
            fh.write("#!/bin/sh\n"
                     "n=$#; i=0\n"
                     "while [ $i -lt $n ]; do\n"
                     "  a=$1; shift\n"
                     "  case \"$a\" in\n"
                     "    --preserve=*)\n"
                     "      a=$(printf '%s\\n' \"$a\" | sed 's/xattr,//g; s/,xattr//g; s/^--preserve=$/--preserve=mode/')\n"
                     "      ;;\n"
                     "  esac\n"
                     "  set -- \"$@\" \"$a\"; i=$((i+1))\n"
                     "done\n"
                     "exec /usr/bin/cp \"$@\"\n")
        os.chmod(cp_wrap, 0o755)
        _run(["mount", "--bind", "/dev", devdir])
        try:
            for depmod in ("/usr/sbin/depmod", "/usr/bin/depmod"):
                if os.path.exists(os.path.join(root, depmod.lstrip("/"))):
                    _chroot(root, [depmod, kver])
                    break
            denv = dict(os.environ)
            denv["PATH"] = "/tmp/dracut-bin:/usr/sbin:/usr/bin:/sbin:/bin"
            r = _run(["chroot", root, "/usr/bin/dracut", "--force", "--kver", kver,
                      f"/boot/initramfs-{kver}.img"], env=denv)
            libcalamares.utils.debug(f"omnios: dracut --kver {kver} rc={r.returncode} {r.stdout} {r.stderr}")
        finally:
            _run(["umount", "-l", devdir])
            shutil.rmtree(wrapdir, ignore_errors=True)
    try:
        firmware_type = gs.value("firmwareType")
    except Exception:
        firmware_type = None
    try:
        efi_mount_point = gs.value("efiSystemPartition")
    except Exception:
        efi_mount_point = None
    _install_limine(root, kernel, kver,
                    firmware_type=firmware_type,
                    efi_mount_point=efi_mount_point)
    return None


def _chosen_kver(root, kernel):
    moddir = os.path.join(root, "usr/lib/modules")
    if not os.path.isdir(moddir):
        return None
    names = sorted(d for d in os.listdir(moddir)
                   if os.path.isdir(os.path.join(moddir, d)))
    if kernel == "cachyos-rc":
        match = [n for n in names if "cachyos" in n and "rc" in n]
    elif kernel == "cachyos":
        match = [n for n in names if "cachyos" in n and "rc" not in n]
    else:
        match = [n for n in names if "cachyos" not in n]
    return (match or names or [None])[0]


def _kernel_boot_image(root, kernel, kver):
    """Path (inside root) of the selected kernel's /boot image."""
    boot = os.path.join(root, "boot")
    if kernel == "cachyos-rc":
        names = ["vmlinuz-linux-cachyos-rc"]
    elif kernel == "cachyos":
        names = ["vmlinuz-linux-cachyos"]
    else:
        names = [f"vmlinuz-{kver}"] if kver else []
    for n in names:
        p = os.path.join(boot, n)
        if os.path.isfile(p):
            return p
    cands = sorted(glob.glob(os.path.join(boot, "vmlinuz-*")))
    if kernel == "cachyos-rc":
        pref = [p for p in cands if "cachyos" in os.path.basename(p) and "rc" in os.path.basename(p)]
    elif kernel == "cachyos":
        pref = [p for p in cands if "cachyos" in os.path.basename(p) and "rc" not in os.path.basename(p)]
    else:
        pref = [p for p in cands if "cachyos" not in os.path.basename(p)]
    return (pref or cands or [None])[0]


def _root_cmdline(root):
    """Build the Limine kernel cmdline root=... rootflags=... from fstab."""
    root_arg = "root=LABEL=omnios"
    rootflags = ""
    fstab = os.path.join(root, "etc/fstab")
    if os.path.isfile(fstab):
        for line in open(fstab, encoding="utf-8", errors="ignore"):
            fields = line.split()
            if len(fields) >= 4 and fields[1] == "/":
                dev = fields[0]
                if dev.startswith(("UUID=", "PARTUUID=", "LABEL=", "/dev/disk/by-")):
                    root_arg = "root=" + dev
                elif dev.startswith("/dev/"):
                    root_arg = "root=" + dev
                opts = fields[3].split(",")
                sv = [o for o in opts if o.startswith("subvol=")]
                if sv:
                    rootflags = "rootflags=" + ",".join(sv)
                break
    parts = [root_arg]
    if rootflags:
        parts.append(rootflags)
    parts += ["rw", "quiet", "splash"]
    return " ".join(parts)


def _root_device(root):
    try:
        with open("/proc/self/mounts", encoding="utf-8", errors="ignore") as fh:
            for line in fh:
                fields = line.split()
                if len(fields) >= 2 and fields[1] == root:
                    return fields[0]
    except Exception:
        pass
    return None


def _parent_disk(part):
    if not part or not part.startswith("/dev/"):
        return None
    try:
        out = subprocess.check_output(["lsblk", "-no", "PKNAME", part],
                                      text=True, stderr=subprocess.DEVNULL)
        lines = [x.strip() for x in out.splitlines() if x.strip()]
        if lines:
            return "/dev/" + lines[0]
    except Exception:
        pass
    name = os.path.basename(part)
    if name[-1:].isdigit():
        if "p" in name and name.rsplit("p", 1)[0][-1:].isdigit():
            base = name.rsplit("p", 1)[0]
        else:
            base = name.rstrip("0123456789")
        return "/dev/" + base if base != name else part
    return part


def _mount_at(root, mount_point):
    """Return the target path when mount_point is a separate mount."""
    p = os.path.join(root, mount_point.lstrip("/"))
    if os.path.isdir(p) and os.path.ismount(p):
        return p
    return None


def _install_boot_tree(dest, limine_src, kimg, initrd, conf, efi=False):
    """Install Limine files at the root of a FAT boot/ESP volume.

    Limine 12 reads only FAT and ISO9660, so the boot files must live on the
    FAT boot or EFI system partition, not on the Btrfs root.
    """
    lim_dir = os.path.join(dest, "limine")
    os.makedirs(lim_dir, exist_ok=True)
    # Use copyfile for the FAT volume: copy2/copystat metadata calls can fail
    # or are meaningless on vfat.
    sys_path = os.path.join(limine_src, "limine-bios.sys")
    if os.path.isfile(sys_path):
        shutil.copyfile(sys_path, os.path.join(lim_dir, "limine-bios.sys"))
    if kimg:
        shutil.copyfile(kimg, os.path.join(lim_dir, "vmlinuz"))
    if initrd and os.path.isfile(initrd):
        shutil.copyfile(initrd, os.path.join(lim_dir, "initramfs.img"))
    for path in (os.path.join(lim_dir, "limine.conf"),
                 os.path.join(dest, "limine.conf")):
        with open(path, "w") as fh:
            fh.write(conf)
    if efi:
        efi_dir = os.path.join(dest, "EFI/BOOT")
        os.makedirs(efi_dir, exist_ok=True)
        for name in ("BOOTX64.EFI", "BOOTIA32.EFI"):
            src = os.path.join(limine_src, name)
            if os.path.isfile(src):
                shutil.copyfile(src, os.path.join(efi_dir, name))
        with open(os.path.join(efi_dir, "limine.conf"), "w") as fh:
            fh.write(conf)


def _install_limine(root, kernel, kver, firmware_type=None,
                    efi_mount_point=None):
    """Install Limine for BIOS and UEFI from the target's FAT boot volumes."""
    limine_src = None
    for cand in (os.path.join(root, "usr/share/limine"), "/usr/share/limine"):
        if os.path.isfile(os.path.join(cand, "BOOTX64.EFI")):
            limine_src = cand
            break
    if not limine_src:
        libcalamares.utils.warning("omnios: Limine payload not found; boot files not installed")
        return

    kimg = _kernel_boot_image(root, kernel, kver)
    if not kimg:
        libcalamares.utils.warning("omnios: no kernel image found for Limine config")
    initrd = os.path.join(root, f"boot/initramfs-{kver}.img") if kver else None
    if not (initrd and os.path.isfile(initrd)):
        libcalamares.utils.warning(f"omnios: initramfs not found for Limine ({initrd})")
        initrd = None

    # The FAT boot volume is mounted at /boot on every automatic layout. The
    # UEFI ESP may be separate (/boot/efi); on a BIOS install /boot itself is
    # an EFI system partition, so a later UEFI boot works without reinstalling.
    conf = ("timeout: 5\n"
            "default_entry: 1\n\n"
            "/OmniOS\n"
            "    protocol: linux\n"
            "    kernel_path: boot():/limine/vmlinuz\n"
            f"    cmdline: {_root_cmdline(root)}\n"
            "    module_path: boot():/limine/initramfs.img\n")

    boot_dest = _mount_at(root, "/boot")
    if boot_dest:
        _install_boot_tree(boot_dest, limine_src, kimg, initrd, conf, efi=True)
        libcalamares.utils.debug(f"omnios: installed Limine boot files on {boot_dest}")
    else:
        # Manual layouts without a separate /boot: keep best-effort files on
        # the root for inspection, but they cannot be read by Limine 12.
        _install_boot_tree(os.path.join(root, "boot"), limine_src,
                           kimg, initrd, conf, efi=False)

    esp = None
    candidates = []
    if efi_mount_point:
        candidates.append(str(efi_mount_point))
    candidates += ["/boot/efi", "/efi"]
    seen = set()
    for cand in candidates:
        if not cand.startswith("/") or cand in seen:
            continue
        seen.add(cand)
        p = _mount_at(root, cand)
        if p and p != boot_dest:
            esp = p
            break
    if esp:
        _install_boot_tree(esp, limine_src, kimg, initrd, conf, efi=True)
        libcalamares.utils.debug(f"omnios: installed Limine UEFI files on {esp}")
    elif not boot_dest:
        libcalamares.utils.warning(
            "omnios: no FAT boot/EFI system partition mounted; Limine cannot read the root filesystem")

    # BIOS: install the Limine stage1/stage2 to the disk holding the root fs.
    # On GPT this also works when the machine is UEFI; keep both boot paths.
    part = _root_device(root)
    disk = _parent_disk(part)
    limine_bin = "/usr/bin/limine"
    if not os.path.exists(limine_bin):
        limine_bin = os.path.join(root, "usr/bin/limine")
    if not disk:
        libcalamares.utils.warning("omnios: root device not found; Limine BIOS not installed")
    elif not os.path.exists(limine_bin):
        libcalamares.utils.warning("omnios: limine tool not found; Limine BIOS not installed")
    else:
        r = _run([limine_bin, "bios-install", disk])
        libcalamares.utils.debug(
            f"omnios: limine bios-install {disk} rc={r.returncode} {r.stdout} {r.stderr}")
        if r.returncode != 0:
            libcalamares.utils.warning(
                f"omnios: limine bios-install failed: {r.stdout} {r.stderr}")
    libcalamares.utils.debug(
        f"omnios: installed Limine boot files (kernel {os.path.basename(kimg) if kimg else None}, kver {kver}, firmware {firmware_type})")
