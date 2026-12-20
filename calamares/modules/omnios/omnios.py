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
     makes sure a systemd-boot entry exists on the ESP.

Choices arrive via Calamares globalstorage from the three
packagechooser instances; keys differ slightly across Calamares
versions, so lookup is deliberately defensive with sane defaults
matching the packagechooser defaults (foot / magikos / sway).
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
    return _run(["chroot", root] + argv)


DESKTOP_PACKAGES = {
    "magikos": ["meta-magikos"],
    "kde": ["meta-kde"],
    "gnome": ["meta-gnome"],
    "xfce": ["meta-xfce"],
}
WM_PACKAGES = {
    "sway": ["sway"],
    "hyprland": ["hyprland"],
    "oxwm": ["oxwm"],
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
    wanted = []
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
        if not os.path.exists(swapfile):
            _run(["btrfs", "filesystem", "mkfile", "--size", "2G", swapfile])
            _run(["chmod", "600", swapfile])
            _run(["mkswap", swapfile])
        with open(fstab, "a", encoding="utf-8") as fh:
            fh.write("/swap/swapfile none swap defaults 0 0\n")
        libcalamares.utils.debug("omnios: created Btrfs swapfile /swap/swapfile (2G)")

    # 6. display manager
    _chroot(root, ["/usr/bin/systemctl", "enable", "sddm.service"])

    # 7. initramfs (for the chosen kernel, explicitly: chroot uname is the
    # live kernel) + boot entry
    kver = _chosen_kver(root, kernel)
    if kver:
        r = _chroot(root, ["/usr/bin/dracut", "--force", "--kver", kver,
                           f"/boot/initramfs-{kver}.img"])
        libcalamares.utils.debug(f"omnios: dracut --kver {kver} rc={r.returncode} {r.stdout} {r.stderr}")
    _ensure_boot_entry(root, kernel)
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


def _ensure_boot_entry(root, kernel="cachyos"):
    """Write a systemd-boot entry if the ESP has none for OmniOS."""
    esp = None
    for cand in sorted(glob.glob(os.path.join(root, "boot/efi")) +
                       glob.glob(os.path.join(root, "boot"))):
        if os.path.isdir(os.path.join(cand, "loader")):
            esp = cand
            break
    if not esp:
        return
    entries = os.path.join(esp, "loader/entries")
    os.makedirs(entries, exist_ok=True)
    if glob.glob(os.path.join(entries, "*omnios*.conf")):
        return
    all_kernels = sorted(glob.glob(os.path.join(root, "boot/vmlinuz-*")))
    if not all_kernels:
        return
    if kernel == "cachyos-rc":
        pref = [k for k in all_kernels if "rc" in os.path.basename(k)]
    elif kernel == "cachyos":
        pref = [k for k in all_kernels
                if "cachyos" in os.path.basename(k) and "rc" not in os.path.basename(k)]
    else:
        pref = [k for k in all_kernels if "cachyos" not in os.path.basename(k)]
    kernel = os.path.basename((pref or all_kernels)[-1])
    # root= is patched by the bootloader module/fstab conventions (UUID);
    # use the /.btrfs subvol as fallback via rootflags if needed.
    with open(os.path.join(entries, "omnios.conf"), "w") as fh:
        fh.write("title   OmniOS\n")
        fh.write(f"linux   /{kernel}\n")
        initrd = kernel.replace("vmlinuz", "initramfs").replace(".img", ".img")
        if os.path.exists(os.path.join(root, "boot", initrd)):
            fh.write(f"initrd  /{initrd}\n")
        fh.write("options root=LABEL=omnios rw quiet splash plymouth.enable=1\n")
