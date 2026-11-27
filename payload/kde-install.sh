#!/bin/sh
# M2582: install KDE Plasma (Wayland) on the phone, with packages fetched
# through the host proxy.
#
# Prerequisites: systemd is running (systemctl is-system-running answers), usb0
# has its address, and serve-proxy.py is running on the host. Missing one of the
# three means waiting for repositories forever.
#
# Usage: sh /root/arch-bringup/kde-install.sh
set -eu

say() { echo "== $*"; }

say '0/5 preconditions'
USE_PROXY=0
if ! ip route 2>/dev/null | grep -q '^default'; then
	if ping -c1 -W2 192.168.42.2 >/dev/null 2>&1 &&
	   curl -s --max-time 10 --proxy http://192.168.42.2:3128 -o /dev/null \
		http://mirror.archlinuxarm.org/aarch64/core/core.db; then
		USE_PROXY=1
	else
		echo '   !! no network: join WiFi, or bring up usb0 + host proxy' >&2
		exit 1
	fi
fi
if [ "$USE_PROXY" = 1 ]; then
	echo '   using the host USB proxy'
	export http_proxy=http://192.168.42.2:3128
	export https_proxy=http://192.168.42.2:3128
else
	echo '   using the phone network directly'
fi

say '1/5 sync the repository indexes'
# The ALARM keyring in the rootfs may be incomplete; pacman.conf already has
# SigLevel = Never.
pacman -Sy --noconfirm

say '2/5 fonts'
# Without the CJK fonts KDE renders interface elements as boxes; DejaVu covers
# Latin, Noto covers CJK.
pacman -S --needed --noconfirm ttf-dejavu noto-fonts

say '3/5 Plasma'
# plasma-meta is Arch's Plasma group: plasma-desktop + plasma-workspace + kwin +
# systemsettings + kscreen + powerdevil + polkit-kde-agent and so on.
# konsole is installed separately because plasma-meta has no terminal, and the
# only entry point on this board is the serial console -- once the session is
# up there has to be a way to open a terminal on the desktop.
pacman -S --needed --noconfirm plasma-meta konsole bluez bluez-utils plasma-keyboard qt6-virtualkeyboard pipewire-audio pipewire-pulse wireplumber openssh networkmanager dnsmasq nftables
systemctl enable bluetooth.service sshd.service
systemctl --global enable pipewire.socket pipewire-pulse.socket wireplumber.service
kwriteconfig6 --file /etc/bluetooth/main.conf --group General --key Name 'MEIZU 22 (M2582)'
kwriteconfig6 --file /etc/xdg/kwinrc --group Wayland --key InputMethod \
	/usr/share/applications/org.kde.plasma.keyboard.desktop
kwriteconfig6 --file /home/M2582/.config/kwinrc --group Wayland --key InputMethod \
	/usr/share/applications/org.kde.plasma.keyboard.desktop
chown M2582:M2582 /home/M2582/.config/kwinrc

say '4/5 Mesa build dependencies (Plasma pulls in a mesa, but ours is rebuilt)'
# These match build-mesa.sh, installed here so that step only compiles.
pacman -S --needed --noconfirm \
	base-devel llvm meson ninja python-mako python-yaml python-packaging \
	wayland-protocols libdrm libxcb libx11 libxext libxshmfence \
	libxxf86vm libelf libglvnd expat zlib zstd

say '5/5 install the helper scripts'
install -m 755 /root/arch-bringup/m2582-kde /usr/local/bin/m2582-kde
install -m 755 /root/arch-bringup/verify-arch.sh /usr/local/bin/verify-arch
echo '   one step left: build Mesa (the distribution package has no Adreno 825)'
echo '   sh /root/arch-bringup/build-mesa.sh'
echo
echo "packages installed: $(pacman -Q | wc -l)"
