# Laptop: start Sway on the tty1 autologin, and a shortcut to bastion.
alias bastion='mosh bastion -- zellij attach --create main'

if [ "$(tty)" = /dev/tty1 ] && [ -z "${WAYLAND_DISPLAY:-}" ]; then
  exec sway
fi
