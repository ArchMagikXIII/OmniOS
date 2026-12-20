# OmniOS live session: start the Calamares installer on tty1.
if [ -z "${OMNIOS_LIVE_STARTED:-}" ] && [ "$(tty)" = "/dev/tty1" ]; then
  export OMNIOS_LIVE_STARTED=1
  export XDG_SESSION_TYPE=wayland
  export XDG_RUNTIME_DIR="/run/user/0"
  mkdir -p "$XDG_RUNTIME_DIR"
  chmod 700 "$XDG_RUNTIME_DIR"
  export WLR_RENDERER="${WLR_RENDERER:-pixman}"
  export LIBSEAT_BACKEND=logind
  if command -v dbus-run-session >/dev/null 2>&1; then
    exec dbus-run-session -- /usr/bin/sway -c /etc/omnios-live/sway.conf >/dev/ttyS0 2>&1
  else
    exec /usr/bin/sway -c /etc/omnios-live/sway.conf >/dev/ttyS0 2>&1
  fi
fi
