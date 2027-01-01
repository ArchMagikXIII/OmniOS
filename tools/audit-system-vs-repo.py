#!/usr/bin/env python3
"""Audit live system vs local repo (/opt/omnios/repo manifest), canonical
staging, and recipes. Exit 1 if any installed pkg is missing from
canonical or has no recipe (base stamps/soname shims included)."""
import json, os, glob, re, subprocess, sys

def live_pkgs():
    # Read the DB directly: pkexec prompts on the console and hangs
    # headless/CI (observed 120s timeout). installed.json is 0600 root,
    # so fall back to pkexec only when the direct read is denied.
    dbp = os.environ.get("OMNI_DB", "/var/lib/omni/installed.json")
    try:
        db = json.load(open(dbp))
        return {n: str(v.get("version", "")) for n, v in db.items()}
    except (OSError, ValueError):
        pass
    out = subprocess.run(["pkexec","omni","list"], capture_output=True, text=True, timeout=120).stdout
    d={}
    for l in out.splitlines():
        p=l.split()
        if len(p)>=2: d[p[0]]=p[1]
    return d

def main():
    root=os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    canon_dir=os.environ.get("DEST", os.path.join(root,"work/canonical-repo"))
    manp=os.environ.get("LOCAL_MANIFEST","/opt/omnios/repo/manifest.json")
    live=live_pkgs()
    local={}
    if os.path.exists(manp):
        local={p["name"]:p["version"] for p in json.load(open(manp))["packages"]}
    canon={os.path.basename(f) for f in glob.glob(canon_dir+"/*.omni")}
    def canon_has(n,v):
        return f"{n}-{v}.omni" in canon or f"{n}-{v.replace(':','_')}.omni" in canon
    recipes={}
    for f in glob.glob(os.path.join(root,"packages/recipes/*.recipe")):
        n=os.path.basename(f)[:-7]
        m=re.search(r"PKGVER=([^\n\"]+)", open(f).read())
        recipes[n]=m.group(1) if m else "?"
    # Base system is built from lfs/base-packages.list, not recipes/.
    baselist=os.path.join(root,"lfs/base-packages.list")
    if os.path.exists(baselist):
        for line in open(baselist):
            parts=line.split()
            if len(parts)>=2 and not line.startswith("#"):
                recipes.setdefault(parts[0], parts[1])
    problems=[]
    for n,v in sorted(live.items()):
        if not canon_has(n,v): problems.append(f"NOT_IN_CANONICAL {n} {v}")
        if n not in recipes: problems.append(f"NO_RECIPE {n} {v}")
        elif recipes[n]!=v and n not in ("gmp","isl","mpfr","mpc","linux-headers"): problems.append(f"RECIPE_VER {n} live={v} recipe={recipes[n]}")
    # --- Dependency closure (sec.11): every depends= in canonical
    # PKGINFO + every recipe DEPENDS of a canonical pkg must resolve
    # to a canonical pkg, a provides=, a recipe, or the base system.
    EXEMPT={"aquamarine","gnome-gdm","gnome-mutter","gnome-shell","hyprcursor","hyprgraphics","hyprutils","kde-kwin","kde-plasma-desktop","kde-plasmashell","xfce-thunar","xfce-xfce4-session","xfce-xfdesktop","xfce-xfwm4","zig"}
    # Compatibility provides emitted by base packages (lfs/base-pkg.sh
    # base_pack; mirrored in build-packages.sh base_provides).
    BASE_ALIASES={"udev","libstdc++","libgcc_s"}
    canon_names=set(); provides=set(); pkginfo_deps=[]
    for f in glob.glob(canon_dir+"/*.omni"):
        out=subprocess.run(["tar","--zstd","-xOf",f,".PKGINFO"],capture_output=True,text=True)
        if out.returncode!=0:
            out=subprocess.run(["tar","--zstd","-xOf",f,"./.PKGINFO"],capture_output=True,text=True)
        d={}; prov=[]; dep_lines=[]
        for l in out.stdout.splitlines():
            if "=" in l:
                k,v=l.split("=",1); k=k.strip(); v=v.strip()
                if k=="provides": prov.append(v)
                elif k=="depends": dep_lines.append(v)
                else: d[k]=v
        if d.get("pkgname"): canon_names.add(d["pkgname"])
        for pv in prov: provides.update(x.split("=")[0] for x in pv.replace(","," ").split())
        for dep in " ".join(dep_lines).replace(","," ").split():
            pkginfo_deps.append((re.split(r"[=< >]",dep)[0], d.get("pkgname")))
    def depbase(x): return re.split(r"[=< >]",x)[0]
    # Recipe PROVIDES count for dependency resolution too (e.g.
    # llvm -> llvm-libs, libglvnd -> egl-x11), so collect them before the
    # canonical PKGINFO closure check.
    for f in glob.glob(os.path.join(root,"packages/recipes/*.recipe")):
        pm=re.search(r'PROVIDES="([^"]*)"',open(f).read())
        if pm: provides.update(depbase(x) for x in pm.group(1).split())
    for b,src in pkginfo_deps:
        if b and b not in EXEMPT and b not in BASE_ALIASES and b not in canon_names and b not in provides and b not in recipes:
            problems.append(f"DEP_MISSING {b} <- {src} (PKGINFO)")
    for f in glob.glob(os.path.join(root,"packages/recipes/*.recipe")):
        name=os.path.basename(f)[:-7]
        if name not in canon_names: continue
        txt=open(f).read(); m=re.search(r'DEPENDS="([^"]*)"',txt)
        for dep in (m.group(1).split() if m else []):
            b=depbase(dep)
            if b and b not in EXEMPT and b not in BASE_ALIASES and b not in canon_names and b not in provides and b not in recipes:
                problems.append(f"DEP_MISSING {b} <- {name} (recipe)")
    # Every canonical pkg name and provides must itself be
    # installable: deps of providers are already checked above via
    # pkginfo_deps, so a provider whose own deps are absent is caught
    # as DEP_MISSING. Keep the name sets for the summary line.
    canon_provides = provides
    notlocal=[n for n in live if n not in local]
    print(f"live={len(live)} canonical={len(canon)} local_manifest={len(local)} recipes={len(recipes)}")
    print(f"installed-not-in-local-repo={len(notlocal)} (expected: converted pkgs ship via canonical)")
    for p in problems: print(p)
    print("AUDIT " + ("FAIL" if problems else "PASS"))
    return 1 if problems else 0

if __name__=="__main__": sys.exit(main())
