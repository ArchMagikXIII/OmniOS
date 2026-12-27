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
  5. ensures a Btrfs swapfile when no swap was configured (unless the
     user explicitly chose swap=none);
  6. guarantees an admin path (wheel sudoers drop-in, group membership)
     and enables SDDM + NetworkManager/iwd + resolved explicitly;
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

# Rolling GitHub release that holds index.txt + *.omni (tools/publish-repo.sh).
# Both installers write this into the target's /etc/omni/repos.conf.
UPDATE_REPO = "https://github.com/ArchMagikXIII/OmniOS/releases/download/repo"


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
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=1800, **kw)
    except subprocess.TimeoutExpired:
        # Fail closed instead of raising mid-install (the disk is
        # already erased by then); callers check returncode.
        import types
        return types.SimpleNamespace(
            returncode=124, stdout="",
            stderr=f"timed out after 1800s: {' '.join(cmd)}")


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
TERMINALS = ("foot", "kitty")  # alacritty not offered: recipe is EXPERIMENTAL
# stock kernel is compiled into the base by lfs/03-boot.sh (nothing to
# install); cachyos choices install the repacked .omni payloads.
KERNEL_PACKAGES = {
    "cachyos": ["kernel-cachyos"],
    "cachyos-rc": ["kernel-cachyos-rc"],
    "stock": [],
}


def _swap_is_none():
    """True when the user explicitly chose 'no swap' in Calamares.

    Calamares' partition module stores a structured dict in
    globalstorage['partitionChoices'] with {'install': ..., 'swap': ...},
    where 'swap' is one of 'none', 'file', 'small', 'suspend', 'reuse'.
    Older builds used a flat swapChoice-ish key, so check both; only an
    explicit 'none' disables the Btrfs swapfile fallback.
    """
    try:
        choices = _gs().value("partitionChoices")
    except Exception:
        choices = None
    if isinstance(choices, dict):
        swap = str(choices.get("swap", "")).strip().lower()
        if swap:
            return swap in ("none", "noswap", "no", "0", "false")
    for k in _all_keys():
        if "swapchoice" not in k.lower().replace("_", "").replace("-", ""):
            continue
        try:
            v = _gs().value(k)
        except Exception:
            continue
        if isinstance(v, bool):
            return not v
        if str(v).strip().lower() in ("none", "noswap", "no", "0", "false"):
            return True
    return False


def _ensure_groups(root, names):
    """Append any missing groups to the target /etc/group.

    Users-module defaultGroups normally creates these, but the base
    system predates render/seat/network, so guarantee them here for the
    usermod below. New GIDs are the lowest free >= 200.
    """
    path = os.path.join(root, "etc/group")
    existing, used = set(), set()
    try:
        lines = open(path, encoding="utf-8", errors="ignore").read().splitlines()
    except Exception:
        lines = []
    for line in lines:
        f = line.split(":")
        if len(f) >= 3:
            existing.add(f[0])
            try:
                used.add(int(f[2]))
            except ValueError:
                pass
    missing = [n for n in names if n not in existing]
    if missing:
        gid = 200
        with open(path, "a", encoding="utf-8") as fh:
            for n in missing:
                while gid in used:
                    gid += 1
                fh.write(f"{n}:x:{gid}:\n")
                used.add(gid)
    return missing


def _fix_gid_collisions(root):
    """Repair legacy base GID collisions in the target /etc/group.

    Old bases assigned video=106 (messagebus), audio=107 (polkitd),
    tty/disk/lp/systemd-* the same 103-105 range. On a fresh install
    no files depend on those numbers yet (membership is by name), so
    renumber the conventional groups to the tree's canonical GIDs.
    The systemd-*/messagebus/polkitd GIDs stay: they are those
    users' primary groups and the D-Bus helper is setgid messagebus.
    """
    desired = {"tty": 112, "disk": 113, "lp": 114, "video": 115,
               "audio": 116, "netdev": 117, "sshd": 121}
    path = os.path.join(root, "etc/group")
    try:
        lines = open(path, encoding="utf-8", errors="ignore").read().splitlines()
    except Exception:
        return
    used = set()
    for line in lines:
        f = line.split(":")
        if len(f) >= 3 and f[0] not in desired:
            try:
                used.add(int(f[2]))
            except ValueError:
                pass
    changed = False
    out = []
    for line in lines:
        f = line.split(":")
        if len(f) >= 3 and f[0] in desired and f[0] != "":
            want = desired[f[0]]
            if want not in used:
                try:
                    if int(f[2]) != want:
                        f[2] = str(want)
                        line = ":".join(f)
                        changed = True
                except ValueError:
                    pass
            used.add(want if f[0] in desired else 0)
        out.append(line)
    if changed:
        with open(path, "w", encoding="utf-8") as fh:
            fh.write("\n".join(out) + "\n")
        libcalamares.utils.debug("omnios: repaired legacy GID collisions in target /etc/group")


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
                     default="stock", contains="kernel")
    if terminal not in TERMINALS:
        terminal = "foot"
    if desktop not in DESKTOP_PACKAGES:
        desktop = "magikos"
    if wm not in WM_PACKAGES:
        wm = "sway"
    if kernel not in KERNEL_PACKAGES:
        kernel = "stock"
    username = _choice("username", "userName", "user", contains="user")
    if not username:
        return ("No username was provided by the users module",
                "omnios job cannot configure the user's home, shell or groups without a username")
    libcalamares.utils.debug(
        f"omnios: choices terminal={terminal} desktop={desktop} wm={wm} kernel={kernel} user={username}")

    # 1. offline repo into target
    live_repo = None
    for cand in ("/run/omnios/repo", "/opt/omnios/repo", "/usr/share/omnios/repo"):
        if os.path.isdir(cand) and glob.glob(os.path.join(cand, "*.omni")):
            live_repo = cand
            break
    if not live_repo:
        return ("Offline package repo not found on the live media",
                "looked in /run/omnios/repo, /opt/omnios/repo, /usr/share/omnios/repo; "
                "refusing to report success for an install with no packages")
    dest = os.path.join(root, "opt/omnios/repo")
    os.makedirs(dest, exist_ok=True)
    repo_files = glob.glob(os.path.join(live_repo, "*.omni"))
    for name in ("index.txt", "index.txt.sig", "manifest.json",
                 "manifest.json.sig"):
        p = os.path.join(live_repo, name)
        if os.path.isfile(p):
            repo_files.append(p)
    for f in repo_files:
        shutil.copy2(f, dest)
    # The release public key travels with the repo; trust it in the target.
    pub = os.path.join(live_repo, "omnios-release.pub")
    if os.path.isfile(pub):
        keys = os.path.join(root, "etc/omni/keys")
        os.makedirs(keys, exist_ok=True)
        shutil.copyfile(pub, os.path.join(keys, "omnios-release.pub"))
        os.chmod(os.path.join(keys, "omnios-release.pub"), 0o644)
    libcalamares.utils.debug(f"omnios: copied offline repo from {live_repo}")

    # Manual/LUKS layouts are unsupported: this job assumes a FAT /boot
    # (and ESP) that Limine can read. Fail here rather than "succeeding"
    # into an unbootable system.
    crypttab = os.path.join(root, "etc/crypttab")
    if os.path.isfile(crypttab):
        # The base ships a comment-only crypttab; only real entries count.
        try:
            entries = [l for l in open(crypttab, encoding="utf-8", errors="ignore")
                       if l.strip() and not l.strip().startswith("#")]
        except Exception:
            entries = []
        if entries:
            return ("Encrypted (LUKS) installs are not supported",
                    "the omnios job requires an unencrypted Btrfs root with a separate FAT /boot")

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
    # Refresh the target loader cache before running its python3/omni: a
    # stale shipped ld.so.cache (missing e.g. libpython) otherwise makes
    # every chroot binary fail to load on a fresh target.
    r_ld = _chroot(root, ["/usr/sbin/ldconfig"])
    if r_ld.returncode != 0:
        return ("ldconfig failed in target",
                (r_ld.stdout or "") + (r_ld.stderr or ""))
    for pkg in wanted:
        r = _chroot(root, ["/usr/bin/omni", "install", "--yes", pkg])
        libcalamares.utils.debug(f"omnios: omni install {pkg} rc={r.returncode} {r.stdout} {r.stderr}")
        if r.returncode != 0:
            return (f"Failed to install {pkg} with omni",
                    (r.stdout or "") + (r.stderr or ""))

    # 2b. add the GitHub update repo for the installed system. Done after the
    # package installs so omni does not fetch the remote repo during setup.
    repos_conf = os.path.join(root, "etc/omni/repos.conf")
    os.makedirs(os.path.dirname(repos_conf), exist_ok=True)
    txt = ""
    if os.path.isfile(repos_conf):
        with open(repos_conf, encoding="utf-8", errors="ignore") as fh:
            txt = fh.read()
    if UPDATE_REPO not in txt.splitlines():
        with open(repos_conf, "a", encoding="utf-8") as fh:
            if txt and not txt.endswith("\n"):
                fh.write("\n")
            fh.write(UPDATE_REPO + "\n")

    # 2c. record the installed generation so `omni upgrade --plan` works
    # without a manual `--adopt` on the new system.
    _write_generation_marker(root, dest)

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
            # Background.qml displays whatever
            # ~/.local/state/magikos/current/background points at; without
            # this symlink the desktop is black on first login.
            # Prefer jpg/png first as a safe fallback for Qt image plugins:
            # decode webp ("Unsupported image format" -> black desktop).
            wallpapers = sorted(
                (f for f in glob.glob(os.path.join(wall_dst, "*"))
                 if os.path.isfile(f) and f.rsplit(".", 1)[-1].lower()
                 in ("jpg", "jpeg", "png", "webp")),
                key=lambda f: (("jpg", "jpeg", "png", "webp").index(
                    f.rsplit(".", 1)[-1].lower()), f))
            if wallpapers:
                first = wallpapers[0]
                link = os.path.join(home, ".local/state/magikos/current/background")
                os.makedirs(os.path.dirname(link), exist_ok=True)
                if os.path.islink(link) or os.path.exists(link):
                    os.unlink(link)
                # Absolute path inside the *installed* system.
                target = "/home/" + username + "/Pictures/Wallpapers/" + os.path.basename(first)
                os.symlink(target, link)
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
            return (f"Target user {username} not found in /etc/passwd",
                    "refusing to leave the new home root-owned")
        elif os.path.isdir(home):
            try:
                for dirpath, dirnames, filenames in os.walk(home):
                    os.lchown(dirpath, uid, gid)
                    for name in dirnames + filenames:
                        os.lchown(os.path.join(dirpath, name), uid, gid)
            except Exception as exc:
                return (f"Could not chown {home} to {username}",
                        str(exc))
        r = _chroot(root, ["/usr/sbin/usermod", "-s", "/usr/bin/fish", username])
        if r.returncode != 0:
            return (f"Failed to set shell for {username}",
                    (r.stdout or "") + (r.stderr or ""))

    # 5. Btrfs swapfile fallback (host storage, before chroot services)
    fstab = os.path.join(root, "etc/fstab")
    has_swap = False
    if os.path.isfile(fstab):
        # Skip comment lines so a commented-out swap entry does not suppress
        # the swapfile fallback.
        fstab_lines = [l for l in open(fstab, encoding="utf-8", errors="ignore")
                       if l.strip() and not l.lstrip().startswith("#")]
        has_swap = any(" swap " in line or "\tswap\t" in line
                       for line in fstab_lines)
    if _swap_is_none():
        libcalamares.utils.debug("omnios: swap choice is 'none'; not creating a swapfile")
    elif not has_swap:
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

    # 6. admin path + network + display manager. None of this may be
    # left to distro presets: an installed system with no sudo grant
    # or no enabled network stack is a failed install.
    _fix_gid_collisions(root)
    # The installed / must be root-owned: if unpackfs preserved a build
    # host uid on the subvolume root, systemd-tmpfiles refuses to create
    # dirs across the ownership transition (/ -> /var), so
    # /var/lib/sddm never appears and the greeter dies. Belt and braces:
    # chown the target root, run sysusers now (creates the sddm user in
    # the target passwd), then create /var/lib/sddm with correct owner.
    try:
        st = os.stat(root)
        if st.st_uid != 0 or st.st_gid != 0:
            os.chown(root, 0, 0)
    except Exception as exc:
        libcalamares.utils.warning(f"omnios: could not chown target root: {exc}")
    if os.path.exists(os.path.join(root, "usr/bin/systemd-sysusers")):
        r = _chroot(root, ["/usr/bin/systemd-sysusers"])
        if r.returncode != 0:
            return ("systemd-sysusers failed in target",
                    (r.stdout or "") + (r.stderr or ""))
    if desktop == "magikos":
        sddm_uid = sddm_gid = None
        try:
            for line in open(os.path.join(root, "etc/passwd"), encoding="utf-8", errors="ignore"):
                f = line.strip().split(":")
                if len(f) >= 4 and f[0] == "sddm":
                    sddm_uid, sddm_gid = int(f[2]), int(f[3])
                    break
        except Exception:
            pass
        sddm_dir = os.path.join(root, "var/lib/sddm")
        os.makedirs(sddm_dir, exist_ok=True)
        if sddm_uid is not None:
            os.chown(sddm_dir, sddm_uid, sddm_gid)
            os.chmod(sddm_dir, 0o750)
        else:
            return ("sddm user not found in target passwd after sysusers",
                    "refusing to enable SDDM without its greeter home (/var/lib/sddm)")
        # Minimal greeter-only Sway config + software rendering scoped strictly
        # to SDDM (the user's desktop session still gets hardware acceleration).
        sddm_etc = os.path.join(root, "etc/sddm")
        sddm_conf_d = os.path.join(root, "etc/sddm.conf.d")
        os.makedirs(sddm_etc, exist_ok=True)
        os.makedirs(sddm_conf_d, exist_ok=True)
        with open(os.path.join(sddm_etc, "sway.conf"), "w", encoding="utf-8") as fh:
            fh.write("# Minimal Sway compositor config for the SDDM login greeter.\n"
                     "xwayland disable\n"
                     "output * bg #1a1b26 solid_color\n")
        with open(os.path.join(sddm_conf_d, "10-wayland.conf"), "w", encoding="utf-8") as fh:
            fh.write("# MagikOS SDDM Wayland Configuration\n"
                     "[General]\n"
                     "DisplayServer=wayland\n"
                     "GreeterEnvironment=QT_QUICK_BACKEND=software\n\n"
                     "[Wayland]\n"
                     "CompositorCommand=env WLR_RENDERER=pixman WLR_DRM_NO_ATOMIC=1 sway -c /etc/sddm/sway.conf\n")
        # Smart Sway wrapper: hardware EGL by default, automatic pixman fallback
        # on GPUs where EGL init fails (e.g. nouveau nvc0 -19, non-3D VMs).
        sway_wrapper = os.path.join(root, "usr/bin/omnios-sway")
        os.makedirs(os.path.dirname(sway_wrapper), exist_ok=True)
        with open(sway_wrapper, "w", encoding="utf-8") as fh:
            fh.write(
                "#!/bin/sh\n"
                'USER_WLR_RENDERER="${WLR_RENDERER:-}"\n'
                "if [ -r /etc/omnios/gpu.env ]; then\n"
                "  set -a\n"
                "  . /etc/omnios/gpu.env\n"
                "  set +a\n"
                "fi\n"
                "if [ -r /etc/omnios/gpu.env.local ]; then\n"
                "  set -a\n"
                "  . /etc/omnios/gpu.env.local\n"
                "  set +a\n"
                "fi\n"
                'if [ -n "$USER_WLR_RENDERER" ]; then\n'
                '  export WLR_RENDERER="$USER_WLR_RENDERER"\n'
                "fi\n"
                'if [ -n "${WLR_RENDERER:-}" ]; then\n'
                '  exec /usr/bin/sway "$@"\n'
                "fi\n"
                'LOG="${XDG_RUNTIME_DIR:-/tmp}/omnios-sway.log"\n'
                "start_ts=$(date +%s)\n"
                '/usr/bin/sway "$@" 2>"$LOG"\n'
                "rc=$?\n"
                "end_ts=$(date +%s)\n"
                'if [ "$rc" -eq 0 ] || [ $((end_ts - start_ts)) -gt 10 ]; then\n'
                '  exit "$rc"\n'
                "fi\n"
                "if grep -qE 'EGL_NOT_INITIALIZED|Base screen init failed|Failed to initialize renderer|failed to create dri2 screen|Failed to create renderer|Could not initialize EGL' \"$LOG\" 2>/dev/null; then\n"
                "  export WLR_RENDERER=pixman\n"
                "  export WLR_NO_HARDWARE_CURSORS=1\n"
                "  export QT_QUICK_BACKEND=software\n"
                "  export LIBGL_ALWAYS_SOFTWARE=1\n"
                '  exec /usr/bin/sway "$@"\n'
                "fi\n"
                'cat "$LOG" >&2 2>/dev/null || true\n'
                'exit "$rc"\n'
            )
        os.chmod(sway_wrapper, 0o755)
        gpu_svc = os.path.join(root, "etc/systemd/system/omnios-gpu-detect.service")
        if os.path.isfile(gpu_svc):
            wants_dir = os.path.join(root, "etc/systemd/system/multi-user.target.wants")
            os.makedirs(wants_dir, exist_ok=True)
            link_path = os.path.join(wants_dir, "omnios-gpu-detect.service")
            if os.path.lexists(link_path):
                os.unlink(link_path)
            os.symlink("../omnios-gpu-detect.service", link_path)
        sway_desktop = os.path.join(root, "usr/share/wayland-sessions/sway.desktop")
        if os.path.isfile(sway_desktop):
            with open(sway_desktop, encoding="utf-8") as fh:
                txt = fh.read()
            new_txt = txt.replace("\nExec=sway\n", "\nExec=/usr/bin/omnios-sway\n")
            if new_txt != txt:
                with open(sway_desktop, "w", encoding="utf-8") as fh:
                    fh.write(new_txt)
    _ensure_groups(root, ["wheel", "render", "seat", "network", "netdev"])
    sudoers_dir = os.path.join(root, "etc/sudoers.d")
    os.makedirs(sudoers_dir, exist_ok=True)
    sudoers = os.path.join(sudoers_dir, "00-wheel")
    with open(sudoers, "w", encoding="utf-8") as fh:
        fh.write("%wheel ALL=(ALL:ALL) ALL\n")
    os.chmod(sudoers, 0o440)
    if os.path.exists(os.path.join(root, "usr/sbin/visudo")):
        r = _chroot(root, ["/usr/sbin/visudo", "-cf", "/etc/sudoers.d/00-wheel"])
        if r.returncode != 0:
            return ("Installed sudoers drop-in failed validation",
                    (r.stdout or "") + (r.stderr or ""))
    r = _chroot(root, ["/usr/sbin/usermod", "-aG", "wheel,render,seat,network,netdev", username])
    if r.returncode != 0:
        return (f"Failed to add {username} to wheel/render/seat/network/netdev",
                (r.stdout or "") + (r.stderr or ""))
    # iwd owns Wi-Fi (NetworkManager's default wpa_supplicant backend is
    # built without nl80211); say so explicitly.
    nm_dir = os.path.join(root, "etc/NetworkManager/conf.d")
    os.makedirs(nm_dir, exist_ok=True)
    with open(os.path.join(nm_dir, "10-omnios.conf"), "w", encoding="utf-8") as fh:
        fh.write("[device]\nwifi.backend=iwd\n")
    # A desktop install uses SDDM; without a desktop there is no display
    # manager, so enable a text login on tty1 (else the screen shows
    # only a blinking cursor).
    login_unit = "sddm.service" if desktop == "magikos" else "getty@tty1.service"
    for unit in (login_unit, "NetworkManager.service", "iwd.service",
                 "systemd-resolved.service", "dbus.socket"):
        r = _chroot(root, ["/usr/bin/systemctl", "enable", unit])
        libcalamares.utils.debug(f"omnios: systemctl enable {unit} rc={r.returncode}")
        if r.returncode != 0:
            return (f"Failed to enable {unit}",
                    (r.stdout or "") + (r.stderr or ""))
    # sddm.service only defines Alias=display-manager.service (no WantedBy),
    # which is pulled in by graphical.target. Without setting default.target to
    # graphical.target, a desktop install boots multi-user.target and never
    # starts SDDM (black screen on tty1).
    target_unit = "graphical.target" if desktop == "magikos" else "multi-user.target"
    r = _chroot(root, ["/usr/bin/systemctl", "set-default", target_unit])
    libcalamares.utils.debug(f"omnios: systemctl set-default {target_unit} rc={r.returncode}")
    if r.returncode != 0:
        return (f"Failed to set default target to {target_unit}",
                (r.stdout or "") + (r.stderr or ""))
    # Audio stack user services (PipeWire + pulse server + WirePlumber).
    # Enabled for every user through /etc/systemd/user so sound and the
    # MagikOS audio panel work without a manual `systemctl --user enable`.
    user_wants = os.path.join(root, "etc/systemd/user/default.target.wants")
    os.makedirs(user_wants, exist_ok=True)
    for unit in ("pipewire.service", "pipewire-pulse.service", "wireplumber.service"):
        link = os.path.join(user_wants, unit)
        if os.path.lexists(link):
            os.unlink(link)
        os.symlink("/usr/lib/systemd/user/" + unit, link)

    # 7. initramfs (for the chosen kernel, explicitly: chroot uname is the
    # live kernel) + boot entry
    kver = _chosen_kver(root, kernel)
    if not kver:
        return (f"No kernel modules found for the chosen kernel ({kernel})",
                "refusing to write a Limine entry pointing at a kernel/initramfs pair that was never built")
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
        # Primary image is hostonly; the second is a generic fallback.
        # Check /boot headroom before generating both (1 GiB FAT by
        # default): two kernels + four initramfs copies must fit.
        boot_free = shutil.disk_usage(os.path.join(root, "boot")).free
        if boot_free < 256 * 1024 * 1024:
            return ("Not enough free space in /boot for kernel and initramfs",
                    f"need at least 256 MiB, have {boot_free // (1024 * 1024)} MiB")
        # Force the common early-KMS GPU drivers for kernels that ship them
        # as modules (e.g. CachyOS). Nouveau is deliberately excluded:
        # early probing on hybrid NVIDIA/Intel laptops is a black-screen
        # class; the stock kernel carries nouveau as a module anyway.
        dracut_conf_dir = os.path.join(root, "etc/dracut.conf.d")
        os.makedirs(dracut_conf_dir, exist_ok=True)
        with open(os.path.join(dracut_conf_dir, "99-omnios-gpu.conf"), "w", encoding="utf-8") as fh:
            fh.write('force_drivers+=" amdgpu i915 "\n'
                     'omit_drivers+=" nouveau "\n')
        _run(["mount", "--bind", "/dev", devdir])
        depmod_err = None
        dracut_r = None
        fallback_r = None
        try:
            depmod_found = False
            for depmod in ("/usr/sbin/depmod", "/usr/bin/depmod"):
                if os.path.exists(os.path.join(root, depmod.lstrip("/"))):
                    depmod_found = True
                    r = _chroot(root, [depmod, kver])
                    if r.returncode != 0:
                        depmod_err = (r.stdout or "") + (r.stderr or "")
                    break
            if not depmod_found:
                depmod_err = "depmod not found in target"
            if depmod_err is None:
                denv = dict(os.environ)
                denv["PATH"] = "/tmp/dracut-bin:/usr/sbin:/usr/bin:/sbin:/bin"
                # Base cp lacks xattr support; tell dracut to omit xattr
                # from its --preserve flags so keymap copies succeed.
                denv["DRACUT_NO_XATTR"] = "1"
                dracut_r = _run(["chroot", root, "/usr/bin/dracut", "--hostonly", "--force", "--kver", kver,
                                 f"/boot/initramfs-{kver}.img"], env=denv)
                libcalamares.utils.debug(f"omnios: dracut --kver {kver} rc={dracut_r.returncode} {dracut_r.stdout} {dracut_r.stderr}")
                if dracut_r.returncode == 0:
                    # Generic fallback image (no hostonly filtering): a
                    # second Limine entry rescues machines where the
                    # hostonly image missed a driver (e.g. GPU/storage
                    # detection failures in the install chroot).
                    fallback_r = _run(["chroot", root, "/usr/bin/dracut", "--no-hostonly", "--force", "--kver", kver,
                                       f"/boot/initramfs-{kver}-fallback.img"], env=denv)
                    libcalamares.utils.debug(f"omnios: dracut fallback --kver {kver} rc={fallback_r.returncode} {fallback_r.stdout} {fallback_r.stderr}")
        finally:
            _run(["umount", "-l", devdir])
            shutil.rmtree(wrapdir, ignore_errors=True)
            # Dracut drops initrd-release into the target root and repoints
            # os-release at it; both belong inside the initramfs only
            # (systemd would boot the installed system in initrd mode and
            # fail at initrd-switch-root).
            for stale in ("etc/initrd-release", "usr/lib/initrd-release"):
                p = os.path.join(root, stale)
                if os.path.islink(p) or os.path.isfile(p):
                    os.unlink(p)
            osrel = os.path.join(root, "usr/lib/os-release")
            if os.path.islink(osrel):
                os.unlink(osrel)
                shutil.copyfile("/usr/lib/os-release", osrel)
                etc_osrel = os.path.join(root, "etc/os-release")
                if os.path.islink(etc_osrel) or os.path.isfile(etc_osrel):
                    os.unlink(etc_osrel)
                os.symlink("../usr/lib/os-release", etc_osrel)
            default_link = os.path.join(root, "usr/lib/systemd/system/default.target")
            if os.path.islink(default_link) or os.path.isfile(default_link):
                os.unlink(default_link)
            os.symlink("multi-user.target", default_link)
        if depmod_err is not None:
            return (f"depmod failed for kernel {kver}", depmod_err)
        if dracut_r is None or dracut_r.returncode != 0:
            out = ((dracut_r.stdout or "") + (dracut_r.stderr or "")) if dracut_r else "dracut did not run"
            return (f"dracut failed for kernel {kver}", out)
        if fallback_r is None or fallback_r.returncode != 0:
            out = ((fallback_r.stdout or "") + (fallback_r.stderr or "")) if fallback_r else "fallback dracut did not run"
            return (f"fallback dracut failed for kernel {kver}", out)
    try:
        firmware_type = gs.value("firmwareType")
    except Exception:
        firmware_type = None
    try:
        efi_mount_point = gs.value("efiSystemPartition")
    except Exception:
        efi_mount_point = None
    err = _install_limine(root, kernel, kver,
                          firmware_type=firmware_type,
                          efi_mount_point=efi_mount_point)
    if err:
        return err
    return None


def _write_generation_marker(root, repo_dir):
    """Write <root>/etc/omni/generation.json for the shipped generation.

    Uses the signed manifest in the target repo when present. Without a
    manifest (older live media) it records an adopted generation-0 baseline
    so upgrades are still possible; the chain check is skipped for adopted
    systems in omni.
    """
    import datetime
    import hashlib
    manifest_path = os.path.join(repo_dir, "manifest.json")
    state = None
    try:
        raw = open(manifest_path, "rb").read()
        m = json.loads(raw.decode("utf-8"))
        if isinstance(m, dict) and isinstance(m.get("generation"), int) \
                and not isinstance(m.get("generation"), bool):
            kernel = m.get("kernel")
            state = {
                "generation": m["generation"],
                "omnios_commit": str(m.get("omnios_commit") or ""),
                "omnipm_version": "",
                "omnipm_commit": "",
                "manifest_sha256": hashlib.sha256(raw).hexdigest(),
                "installed_at": datetime.datetime.now(
                    datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                "kernel": str(kernel.get("version") or "")
                if isinstance(kernel, dict) else "",
                "previous_generation": m.get("previous_generation"),
                "backup": None,
            }
    except Exception as exc:
        libcalamares.utils.debug(f"omnios: no usable manifest for generation marker: {exc}")
    if state is None:
        state = {
            "generation": 0,
            "omnios_commit": "adopted",
            "omnipm_version": "",
            "omnipm_commit": "",
            "manifest_sha256": None,
            "installed_at": datetime.datetime.now(
                datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "kernel": "",
            "previous_generation": None,
            "backup": None,
        }
    try:
        pin_file = os.path.join(root, "etc/omni/omnipm-commit")
        if os.path.isfile(pin_file):
            state["omnipm_commit"] = open(
                pin_file, encoding="utf-8", errors="ignore").read().strip()
    except OSError:
        pass
    for init in glob.glob(os.path.join(
            root, "usr/lib/python*/site-packages/omni/__init__.py")):
        try:
            for line in open(init, encoding="utf-8", errors="ignore"):
                if line.startswith("__version__"):
                    state["omnipm_version"] = line.split("=", 1)[1].strip().strip("\"'")
                    break
        except OSError:
            pass
        if state["omnipm_version"]:
            break
    out = os.path.join(root, "etc/omni/generation.json")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    tmp = out + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        fh.write(json.dumps(state, indent=2, sort_keys=True) + "\n")
    os.chmod(tmp, 0o644)
    os.replace(tmp, out)
    libcalamares.utils.debug(
        f"omnios: recorded generation {state['generation']} in /etc/omni/generation.json")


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
    # No any-kernel fallback: pairing a chosen kernel image with another
    # kernel's modules/initramfs produces an unbootable install.
    return match[0] if match else None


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
    # No any-vmlinuz fallback (see _chosen_kver).
    return pref[0] if pref else None


def _root_cmdline(root):
    """Build the Limine kernel cmdline root=... rootflags=... from fstab.

    Fail closed: never guess root=LABEL=omnios when fstab is missing or
    has no usable root entry, because that silently yields an unbootable
    system on manual or non-standard layouts.
    """
    root_arg = None
    rootflags = ""
    fstab = os.path.join(root, "etc/fstab")
    if os.path.isfile(fstab):
        for line in open(fstab, encoding="utf-8", errors="ignore"):
            if line.lstrip().startswith("#"):
                continue
            fields = line.split()
            if len(fields) >= 4 and fields[1] == "/":
                dev = fields[0]
                if dev.startswith(("UUID=", "PARTUUID=", "LABEL=", "/dev/disk/by-", "/dev/")):
                    root_arg = "root=" + dev
                opts = fields[3].split(",")
                sv = [o for o in opts if o.startswith("subvol=")]
                if sv:
                    rootflags = "rootflags=" + ",".join(sv)
                break
    if not root_arg:
        raise RuntimeError("cannot derive root= from target fstab; refusing to write a guessed Limine cmdline")
    parts = [root_arg]
    if rootflags:
        parts.append(rootflags)
    # Match the live ISO hardening: plymouthd's DRM/VT handoff can wedge
    # boot and hide the login prompt or desktop greeter.
    parts += ["rw", "quiet", "plymouth.enable=0",
              "systemd.show_status=false", "systemd.log_level=warning"]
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


def _fstype_of(path):
    """Filesystem type of the mount backing path (vfat expected for Limine)."""
    try:
        out = subprocess.check_output(["findmnt", "-no", "FSTYPE", "-T", path],
                                      text=True, stderr=subprocess.DEVNULL)
        fstype = out.strip().splitlines()[-1].strip() if out.strip() else ""
        if fstype:
            return fstype
    except Exception:
        pass
    try:
        with open("/proc/self/mounts", encoding="utf-8", errors="ignore") as fh:
            mounts = [l.split() for l in fh if len(l.split()) >= 3]
        target = os.path.realpath(path)
        best = None
        for fields in mounts:
            mp = os.path.realpath(fields[1])
            if (target == mp or target.startswith(mp.rstrip("/") + "/")) and (
                    best is None or len(mp) > len(best[1])):
                best = (fields[2], mp)
        if best:
            return best[0]
    except Exception:
        pass
    return ""


def _copy_verified(src, dst):
    """Copy Limine payload onto FAT and fail if the copy is incomplete."""
    shutil.copyfile(src, dst)
    if not os.path.isfile(dst) or os.path.getsize(dst) != os.path.getsize(src):
        raise RuntimeError(f"Limine boot file copy failed or truncated: {src} -> {dst}")


def _install_boot_tree(dest, limine_src, kimg, initrd, conf, efi=False,
                       fallback_initrd=None):
    """Install Limine files at the root of a FAT boot/ESP volume.

    Limine 12 reads only FAT and ISO9660, so the boot files must live on the
    FAT boot or EFI system partition, not on the Btrfs root. Every required
    payload copy is verified, never silently skipped.
    """
    fstype = _fstype_of(dest)
    if fstype not in ("vfat", "msdos", "fat", "fat16", "fat32"):
        raise RuntimeError(f"Limine boot volume {dest} is {fstype or 'unknown'}, expected FAT")
    lim_dir = os.path.join(dest, "limine")
    os.makedirs(lim_dir, exist_ok=True)
    # Use copyfile for the FAT volume: copy2/copystat metadata calls can fail
    # or are meaningless on vfat.
    sys_path = os.path.join(limine_src, "limine-bios.sys")
    if not os.path.isfile(sys_path):
        raise RuntimeError(f"Limine BIOS payload missing: {sys_path}")
    _copy_verified(sys_path, os.path.join(lim_dir, "limine-bios.sys"))
    if not kimg or not os.path.isfile(kimg):
        raise RuntimeError(f"Kernel image missing: {kimg}")
    _copy_verified(kimg, os.path.join(lim_dir, "vmlinuz"))
    if not initrd or not os.path.isfile(initrd):
        raise RuntimeError(f"Initramfs missing: {initrd}")
    _copy_verified(initrd, os.path.join(lim_dir, "initramfs.img"))
    if fallback_initrd and os.path.isfile(fallback_initrd):
        _copy_verified(fallback_initrd,
                       os.path.join(lim_dir, "initramfs-fallback.img"))
    conf_bytes = conf.encode("utf-8")
    for path in (os.path.join(lim_dir, "limine.conf"),
                 os.path.join(dest, "limine.conf")):
        with open(path, "wb") as fh:
            fh.write(conf_bytes)
        if os.path.getsize(path) != len(conf_bytes):
            raise RuntimeError(f"Limine config copy failed: {path}")
    if efi:
        efi_dir = os.path.join(dest, "EFI/BOOT")
        os.makedirs(efi_dir, exist_ok=True)
        for name in ("BOOTX64.EFI", "BOOTIA32.EFI"):
            src = os.path.join(limine_src, name)
            if not os.path.isfile(src):
                raise RuntimeError(f"Limine UEFI payload missing: {src}")
            _copy_verified(src, os.path.join(efi_dir, name))
        conf_path = os.path.join(efi_dir, "limine.conf")
        with open(conf_path, "wb") as fh:
            fh.write(conf_bytes)
        if os.path.getsize(conf_path) != len(conf_bytes):
            raise RuntimeError(f"Limine config copy failed: {conf_path}")


def _bios_boot_partition_index(disk):
    """GPT index (1-based) of the BIOS boot partition on disk, or None.

    Matches the BIOS-boot type GUID via lsblk; falls back to the
    smallest partition <= 2 MiB (the automatic layout's 1 MiB
    bios_grub partition).
    """
    guid = "21686148-6449-6e6f-744e-656564454649"
    try:
        out = subprocess.check_output(
            ["lsblk", "-rbno", "NAME,SIZE,PARTTYPE", disk],
            text=True, stderr=subprocess.DEVNULL)
    except Exception:
        return None
    parts = []
    for line in out.splitlines():
        f = line.split()
        if len(f) < 2:
            continue
        name, size = f[0], f[1]
        parttype = f[2] if len(f) > 2 else ""
        base = os.path.basename(name)
        num = base.rsplit("p", 1)[-1] if base.startswith("nvme") or base.startswith("mmcblk") else "".join(ch for ch in base[len(os.path.basename(disk)):] if ch.isdigit())
        try:
            ndx = int(num) if num else None
            ssize = int(size)
        except ValueError:
            continue
        if ndx:
            parts.append((ndx, ssize, parttype.lower()))
    for ndx, _size, parttype in parts:
        if parttype == guid:
            return ndx
    small = [(size, ndx) for ndx, size, _t in parts if size <= 2 * 1024 * 1024]
    return min(small)[1] if small else None


def _install_limine(root, kernel, kver, firmware_type=None,
                    efi_mount_point=None):
    """Install Limine for BIOS and UEFI from the target's FAT boot volumes."""
    limine_src = None
    for cand in (os.path.join(root, "usr/share/limine"), "/usr/share/limine"):
        if os.path.isfile(os.path.join(cand, "BOOTX64.EFI")):
            limine_src = cand
            break
    if not limine_src:
        return ("Limine boot payload not found in the target",
                "looked in <target>/usr/share/limine and /usr/share/limine; "
                "refusing to report success for an unbootable install")

    kimg = _kernel_boot_image(root, kernel, kver)
    if not kimg:
        return (f"No kernel image found for the chosen kernel ({kernel})",
                "refusing to write a Limine entry pointing at a kernel that was never installed")
    initrd = os.path.join(root, f"boot/initramfs-{kver}.img") if kver else None
    if not (initrd and os.path.isfile(initrd)):
        return (f"Initramfs not found for kernel {kver}",
                f"expected {initrd}; dracut did not produce it")

    # The FAT boot volume is mounted at /boot on every automatic layout. The
    # UEFI ESP may be separate (/boot/efi); on a BIOS install /boot itself is
    # an EFI system partition, so a later UEFI boot works without reinstalling.
    fallback_initrd = os.path.join(root, f"boot/initramfs-{kver}-fallback.img") if kver else None
    if not (fallback_initrd and os.path.isfile(fallback_initrd)):
        fallback_initrd = None
    try:
        root_cmdline = _root_cmdline(root)
    except RuntimeError as exc:
        return ("Cannot determine root= for Limine", str(exc))
    conf = ("timeout: 5\n"
            "default_entry: 1\n\n"
            "/OmniOS\n"
            "    protocol: linux\n"
            "    kernel_path: boot():/limine/vmlinuz\n"
            f"    cmdline: {root_cmdline}\n"
            "    module_path: boot():/limine/initramfs.img\n")
    if fallback_initrd:
        conf += ("\n/OmniOS (fallback initramfs)\n"
                 "    protocol: linux\n"
                 "    kernel_path: boot():/limine/vmlinuz\n"
                 f"    cmdline: {root_cmdline}\n"
                 "    module_path: boot():/limine/initramfs-fallback.img\n")
    # Rescue entry: some GPUs hang indefinitely in DRM modeset during
    # early boot (observed on Intel i915 and hybrid AMD/NVIDIA laptops:
    # black screen with backlight after Limine). nomodeset falls back
    # to the firmware framebuffer and always reaches userspace.
    conf += ("\n/OmniOS (nomodeset)\n"
             "    protocol: linux\n"
             "    kernel_path: boot():/limine/vmlinuz\n"
             f"    cmdline: {root_cmdline} nomodeset\n"
             "    module_path: boot():/limine/initramfs.img\n")

    boot_dest = _mount_at(root, "/boot")
    if boot_dest:
        try:
            _install_boot_tree(boot_dest, limine_src, kimg, initrd, conf, efi=True,
                               fallback_initrd=fallback_initrd)
        except (OSError, RuntimeError) as exc:
            return ("Failed to install Limine boot files on /boot", str(exc))
        libcalamares.utils.debug(f"omnios: installed Limine boot files on {boot_dest}")
    else:
        # Manual layouts without a separate FAT /boot: Limine 12 cannot
        # read the Btrfs root, so this layout cannot boot. Fail instead
        # of silently writing files Limine will never see.
        return ("No FAT /boot partition is mounted",
                "the omnios job requires the automatic layout (separate FAT /boot); "
                "manual layouts without one are unsupported")

    fw = str(firmware_type).lower() if firmware_type else ""
    uefi = fw in ("uefi", "efi")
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
        try:
            _install_boot_tree(esp, limine_src, kimg, initrd, conf, efi=True,
                               fallback_initrd=fallback_initrd)
        except (OSError, RuntimeError) as exc:
            return ("Failed to install Limine UEFI files on ESP", str(exc))
        libcalamares.utils.debug(f"omnios: installed Limine UEFI files on {esp}")
    elif uefi:
        # UEFI boot needs an ESP. /boot carrying EFI/BOOT is acceptable only
        # when it is itself the ESP (no separate ESP mount point was expected);
        # a named or mounted separate ESP that is missing is fatal.
        expected = str(efi_mount_point or "").rstrip("/")
        boot_has_efi = os.path.isfile(os.path.join(boot_dest, "EFI/BOOT/BOOTX64.EFI"))
        if expected and expected not in ("/", "/boot") and not boot_has_efi:
            return ("UEFI system partition is not mounted",
                    f"expected the ESP at {expected}; refusing to report success for an unbootable UEFI install")
        if not boot_has_efi:
            return ("No UEFI system partition found",
                    "UEFI install needs a FAT ESP with Limine; none is mounted at /boot or /boot/efi")

    # BIOS: install the Limine stage1/stage2 to the disk holding the root fs.
    # On GPT this also works when the machine is UEFI; keep both boot paths.
    part = _root_device(root)
    disk = _parent_disk(part)
    limine_bin = "/usr/bin/limine"
    if not os.path.exists(limine_bin):
        limine_bin = os.path.join(root, "usr/bin/limine")
    # BIOS boot needs the stage1/stage2 on the disk; without it a BIOS
    # machine cannot boot at all. On a known-UEFI install the ESP
    # fallback loader is the boot path, so a BIOS failure is a warning.
    # (Calamares reports the firmware as "uefi"/"efi"/"bios" depending
    # on version; normalize before comparing.)
    bios_fatal = not uefi
    if not disk:
        msg = "omnios: root device not found; Limine BIOS not installed"
        if bios_fatal:
            return ("Root device not found; cannot install BIOS bootloader", msg)
        libcalamares.utils.warning(msg)
    elif not os.path.exists(limine_bin):
        msg = "omnios: limine tool not found; Limine BIOS not installed"
        if bios_fatal:
            return ("Limine tool not found; cannot install BIOS bootloader", msg)
        libcalamares.utils.warning(msg)
    else:
        # Plain autodetect matches the BIOS-boot GUID bytewise and can
        # miss KPMcore-written partitions; pass the index explicitly,
        # then retry with --force, before declaring failure.
        attempts = [[limine_bin, "bios-install", disk]]
        ndx = _bios_boot_partition_index(disk)
        if ndx:
            attempts.append([limine_bin, "bios-install", disk, str(ndx)])
            attempts.append([limine_bin, "bios-install", "--force", disk, str(ndx)])
        r = None
        for cmd in attempts:
            r = _run(cmd)
            libcalamares.utils.debug(
                f"omnios: limine {' '.join(cmd[1:])} rc={r.returncode} {r.stdout} {r.stderr}")
            if r.returncode == 0:
                break
        if r is None or r.returncode != 0:
            out = ((r.stdout or "") + (r.stderr or "")) if r else "bios-install did not run"
            if bios_fatal:
                return (f"limine bios-install failed on {disk}", out)
            libcalamares.utils.warning(f"omnios: limine bios-install failed: {out}")
    libcalamares.utils.debug(
        f"omnios: installed Limine boot files (kernel {os.path.basename(kimg) if kimg else None}, kver {kver}, firmware {firmware_type})")
