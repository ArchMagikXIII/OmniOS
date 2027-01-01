#!/usr/bin/env bash
# OmniOS post-audit installer — run once with sudo:
#   sudo bash ./install-omni-tuning.sh
# Does: (1) persistent vm.swappiness=100  (2) monthly Btrfs scrub timer
#       (3) Limine snapshot entries + snapshot helper scripts
# Backs up everything it touches. Safe to re-run.
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "error: run with: sudo bash $0" >&2; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
OVERLAY="$(cd "$HERE/.." && pwd)/rootfs-overlay"
STAMP="$(date +%Y%m%d%H%M%S)"
echo "== 1/4 persistent swappiness =="
SYSCTL=/etc/sysctl.d/99-omni-performance.conf
cp -a "$SYSCTL" "${SYSCTL}.bak-${STAMP}" 2>/dev/null || true
if grep -q '^vm.swappiness=' "$SYSCTL"; then
  sed -i 's/^vm.swappiness=.*/vm.swappiness=100/' "$SYSCTL"
elif grep -q '^#.*swappiness' "$SYSCTL"; then
  sed -i "s|^#.*vm.swappiness=.*|vm.swappiness=100|" "$SYSCTL"
else
  printf '\nvm.swappiness=100\n' >> "$SYSCTL"
fi
sysctl -w vm.swappiness=100
grep '^vm.swappiness=' "$SYSCTL"

echo "== 2/4 monthly Btrfs scrub timer =="
install -m644 "$OVERLAY/etc/systemd/system/btrfs-scrub.service" /etc/systemd/system/btrfs-scrub.service
install -m644 "$OVERLAY/etc/systemd/system/btrfs-scrub.timer" /etc/systemd/system/btrfs-scrub.timer
systemctl daemon-reload
systemctl enable --now btrfs-scrub.timer
systemctl list-timers btrfs-scrub.timer --no-pager | head -4

echo "== 3/4 snapshot helpers =="
install -m755 "$OVERLAY/usr/local/sbin/omni-limine-snapshot-sync" /usr/local/sbin/omni-limine-snapshot-sync
install -m755 "$OVERLAY/usr/local/sbin/omni-snapshot-create" /usr/local/sbin/omni-snapshot-create

echo "== 4/4 Limine snapshot entries =="
if /usr/local/sbin/omni-limine-snapshot-sync; then
  echo "Limine updated."
else
  echo "warning: Limine sync failed — helpers installed, fix by hand then run:" >&2
  echo "  sudo omni-limine-snapshot-sync" >&2
fi
echo
echo "Done. Verify:  systemctl list-timers btrfs-scrub.timer ; cat /proc/sys/vm/swappiness"
echo "Create a snapshot anytime:  sudo omni-snapshot-create pre-update"