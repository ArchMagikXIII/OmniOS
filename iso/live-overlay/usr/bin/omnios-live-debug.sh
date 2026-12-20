#!/bin/sh
# Temporary diagnostic dump to serial console.
OUT=/dev/ttyS0
sleep 45
{
  echo "=== OMNIO-DEBUG ==="
  echo "--- top ---"; top -b -n 1 | head -20
  echo "--- proc states ---"; for p in $(pgrep -f "sway|calamares"); do printf "%s %s " "$p" "$(cat /proc/$p/comm 2>/dev/null)"; awk '{print "state=" $3 " utime=" $14 " stime=" $15 " wchan=" $35}' /proc/$p/stat 2>/dev/null; done
  echo "--- omnios-live status ---"; systemctl status omnios-live --no-pager -l | head -30
  echo "--- omnios-live log head ---"; head -80 /run/omnios-sway.log 2>&1
  echo "--- omnios-live log drm ---"; grep -iE "drm|virtual|modeset|render|backend|session|seat|error|fail" /run/omnios-sway.log 2>&1 | head -120
  echo "--- omnios-live log ---"; tail -80 /run/omnios-sway.log 2>&1
  echo "--- omnios-live journal ---"; journalctl -b -u omnios-live --no-pager -l | tail -50
  echo "--- logind journal ---"; journalctl -b -u systemd-logind --no-pager -l | tail -160
  echo "--- user units ---"; systemctl status user-runtime-dir@0.service user@0.service --no-pager -l 2>&1 | head -40
  echo "--- user journal ---"; journalctl -b -u user-runtime-dir@0.service -u user@0.service --no-pager -l | tail -60
  echo "--- all errors ---"; journalctl -b -p err --no-pager -l | tail -40
  echo "--- sessions ---"; loginctl list-sessions --no-pager
  echo "--- session 1 ---"; loginctl show-session 1 --no-pager 2>&1 | head -25
  echo "--- dri/tty ---"; ls -l /dev/dri /dev/tty1 /run/user/0 2>&1
  echo "--- sway build ---"; sway --version 2>&1 | head -3
  echo "--- calamares coredump ---"; coredumpctl info calamares --no-pager 2>&1 | head -60
  echo "--- ps ---"; ps -ef | grep -E 'systemd|sway|omni' | grep -v grep
  echo "=== END-DEBUG ==="
} > "$OUT" 2>&1
