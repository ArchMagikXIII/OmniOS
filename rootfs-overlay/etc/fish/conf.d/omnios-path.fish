# OmniOS: system-wide PATH should include sbin dirs for all users
# (iproute2's ip, ss etc. live in /usr/sbin; the default session PATH
# from pam_env/systemd user manager only has /usr/local/bin:/usr/bin:/bin).
fish_add_path --global /usr/local/sbin /usr/sbin
